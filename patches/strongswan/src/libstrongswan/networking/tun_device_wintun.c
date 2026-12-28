/*
 * Copyright (C) 2026 Jonathan GENTILHOMME
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * Wintun backend for tun_device_t on Windows (CloisonOS Windows nomad client,
 * client-windows#1, step 1B). Included by tun_device.c when WIN32 is defined;
 * distributed under the license of strongSwan (GPLv2 or later).
 *
 * The kernel-libipsec router waits on file descriptors with poll(), which on
 * Windows only works with sockets, whereas Wintun signals received packets
 * through an event HANDLE. A waiter thread therefore bridges the Wintun read
 * event to an internal loopback socket pair: get_fd() returns the read end,
 * read_packet() drains the Wintun ring and, once the ring is empty, drains the
 * wake-up bytes and lets the waiter wait for the next Wintun event.
 */

#include <errno.h>
#include <winsock2.h>
#include <ws2tcpip.h>

/* strongSwan defines its own CALLBACK() macro (utils/utils.h): restore the
 * Windows calling convention while parsing the Windows and Wintun headers */
#pragma push_macro("CALLBACK")
#undef CALLBACK
#define CALLBACK __stdcall
#include <iphlpapi.h>
#include <netioapi.h>
#include "wintun.h"
#pragma pop_macro("CALLBACK")

#include <utils/debug.h>

/** Size of the Wintun ring buffers (power of two, 4 MiB) */
#define WINTUN_RING_CAPACITY 0x400000

/** Maximum length of an adapter name */
#define WINTUN_NAME_MAX 64

/** Wintun API, resolved from wintun.dll */
static struct {
	HMODULE dll;
	WINTUN_CREATE_ADAPTER_FUNC *CreateAdapter;
	WINTUN_CLOSE_ADAPTER_FUNC *CloseAdapter;
	WINTUN_GET_ADAPTER_LUID_FUNC *GetAdapterLUID;
	WINTUN_START_SESSION_FUNC *StartSession;
	WINTUN_END_SESSION_FUNC *EndSession;
	WINTUN_GET_READ_WAIT_EVENT_FUNC *GetReadWaitEvent;
	WINTUN_RECEIVE_PACKET_FUNC *ReceivePacket;
	WINTUN_RELEASE_RECEIVE_PACKET_FUNC *ReleaseReceivePacket;
	WINTUN_ALLOCATE_SEND_PACKET_FUNC *AllocateSendPacket;
	WINTUN_SEND_PACKET_FUNC *SendPacket;
} wintun;

static INIT_ONCE wintun_once = INIT_ONCE_STATIC_INIT;

/**
 * Load wintun.dll from the application directory or System32 only, never from
 * the current directory or PATH (DLL hijacking).
 */
static BOOL WINAPI wintun_load(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	HMODULE dll;

	dll = LoadLibraryExW(L"wintun.dll", NULL,
						 LOAD_LIBRARY_SEARCH_APPLICATION_DIR |
						 LOAD_LIBRARY_SEARCH_SYSTEM32);
	if (!dll)
	{
		DBG1(DBG_LIB, "loading wintun.dll failed: %u", GetLastError());
		return FALSE;
	}
#define WINTUN_RESOLVE(f) \
	if (!(wintun.f = (void*)GetProcAddress(dll, "Wintun" #f))) \
	{ \
		DBG1(DBG_LIB, "wintun.dll lacks Wintun" #f); \
		FreeLibrary(dll); \
		return FALSE; \
	}
	WINTUN_RESOLVE(CreateAdapter)
	WINTUN_RESOLVE(CloseAdapter)
	WINTUN_RESOLVE(GetAdapterLUID)
	WINTUN_RESOLVE(StartSession)
	WINTUN_RESOLVE(EndSession)
	WINTUN_RESOLVE(GetReadWaitEvent)
	WINTUN_RESOLVE(ReceivePacket)
	WINTUN_RESOLVE(ReleaseReceivePacket)
	WINTUN_RESOLVE(AllocateSendPacket)
	WINTUN_RESOLVE(SendPacket)
#undef WINTUN_RESOLVE
	wintun.dll = dll;
	return TRUE;
}

typedef struct private_tun_device_t private_tun_device_t;

struct private_tun_device_t {

	/** Public interface */
	tun_device_t public;

	/** Wintun adapter and session */
	WINTUN_ADAPTER_HANDLE adapter;
	WINTUN_SESSION_HANDLE session;

	/** LUID of the adapter, for IP Helper calls */
	NET_LUID luid;

	/** Adapter name */
	char name[WINTUN_NAME_MAX];

	/** Wake-up socket pair: [0] returned by get_fd(), [1] written by waiter */
	int wake[2];

	/** Wintun read event, stop and drained events, waiter thread */
	HANDLE read_event;
	HANDLE quit;
	HANDLE drained;
	HANDLE waiter;

	/** Address, netmask and MTU */
	host_t *address;
	uint8_t netmask;
	int mtu;
};

/**
 * Waiter thread: signal the socket pair when Wintun has packets, then wait
 * until read_packet() has emptied the ring before waiting again.
 */
static DWORD WINAPI waiter_thread(LPVOID arg)
{
	private_tun_device_t *this = arg;
	HANDLE ready[] = { this->read_event, this->quit };
	HANDLE empty[] = { this->drained, this->quit };
	char byte = 1;

	while (TRUE)
	{
		if (WaitForMultipleObjects(2, ready, FALSE, INFINITE) != WAIT_OBJECT_0)
		{
			break;
		}
		if (send(this->wake[1], &byte, 1, 0) != 1)
		{
			DBG1(DBG_LIB, "waking up TUN reader failed: %d", WSAGetLastError());
		}
		if (WaitForMultipleObjects(2, empty, FALSE, INFINITE) != WAIT_OBJECT_0)
		{
			break;
		}
	}
	return 0;
}

/** Discard pending wake-up bytes (non-blocking socket) */
static void drain_wake(private_tun_device_t *this)
{
	char buf[64];

	while (recv(this->wake[0], buf, sizeof(buf), 0) > 0)
	{
		/* nop */
	}
}

METHOD(tun_device_t, read_packet, bool,
	private_tun_device_t *this, chunk_t *packet)
{
	DWORD size;
	BYTE *data;

	data = wintun.ReceivePacket(this->session, &size);
	if (!data)
	{
		if (GetLastError() != ERROR_NO_MORE_ITEMS)
		{
			DBG1(DBG_LIB, "reading from TUN device %s failed: %u", this->name,
				 GetLastError());
		}
		/* ring empty: consume the wake-up and let the waiter wait again */
		drain_wake(this);
		SetEvent(this->drained);
		return FALSE;
	}
	*packet = chunk_clone(chunk_create(data, size));
	wintun.ReleaseReceivePacket(this->session, data);
	return TRUE;
}

METHOD(tun_device_t, write_packet, bool,
	private_tun_device_t *this, chunk_t packet)
{
	BYTE *data;

	if (!packet.len || packet.len > 0xFFFF)
	{
		return FALSE;
	}
	data = wintun.AllocateSendPacket(this->session, packet.len);
	if (!data)
	{
		DBG1(DBG_LIB, "writing to TUN device %s failed: %u", this->name,
			 GetLastError());
		return FALSE;
	}
	memcpy(data, packet.ptr, packet.len);
	wintun.SendPacket(this->session, data);
	return TRUE;
}

METHOD(tun_device_t, set_address, bool,
	private_tun_device_t *this, host_t *addr, uint8_t netmask)
{
	MIB_UNICASTIPADDRESS_ROW row;
	DWORD err;

	InitializeUnicastIpAddressEntry(&row);
	row.InterfaceLuid = this->luid;
	memcpy(&row.Address, addr->get_sockaddr(addr), *addr->get_sockaddr_len(addr));
	row.OnLinkPrefixLength = netmask;
	row.DadState = IpDadStatePreferred;
	err = CreateUnicastIpAddressEntry(&row);
	if (err != NO_ERROR && err != ERROR_OBJECT_ALREADY_EXISTS)
	{
		DBG1(DBG_LIB, "assigning %H/%u to TUN device %s failed: %u", addr,
			 netmask, this->name, err);
		return FALSE;
	}
	DESTROY_IF(this->address);
	this->address = addr->clone(addr);
	this->netmask = netmask;
	return TRUE;
}

METHOD(tun_device_t, get_address, host_t*,
	private_tun_device_t *this, uint8_t *netmask)
{
	if (netmask && this->address)
	{
		*netmask = this->netmask;
	}
	return this->address;
}

METHOD(tun_device_t, up, bool,
	private_tun_device_t *this)
{
	/* a Wintun adapter is up as long as its session is running */
	return this->session != NULL;
}

METHOD(tun_device_t, set_mtu, bool,
	private_tun_device_t *this, int mtu)
{
	MIB_IPINTERFACE_ROW row;
	DWORD err;

	InitializeIpInterfaceEntry(&row);
	row.InterfaceLuid = this->luid;
	row.Family = AF_INET;
	err = GetIpInterfaceEntry(&row);
	if (err == NO_ERROR)
	{
		row.NlMtu = mtu;
		/* required for SetIpInterfaceEntry() on IPv4 */
		row.SitePrefixLength = 0;
		err = SetIpInterfaceEntry(&row);
	}
	if (err != NO_ERROR)
	{
		DBG1(DBG_LIB, "setting MTU %d on TUN device %s failed: %u", mtu,
			 this->name, err);
		return FALSE;
	}
	this->mtu = mtu;
	return TRUE;
}

METHOD(tun_device_t, get_mtu, int,
	private_tun_device_t *this)
{
	MIB_IPINTERFACE_ROW row;

	if (!this->mtu)
	{
		InitializeIpInterfaceEntry(&row);
		row.InterfaceLuid = this->luid;
		row.Family = AF_INET;
		if (GetIpInterfaceEntry(&row) == NO_ERROR)
		{
			this->mtu = row.NlMtu;
		}
	}
	return this->mtu;
}

METHOD(tun_device_t, get_name, char*,
	private_tun_device_t *this)
{
	return this->name;
}

METHOD(tun_device_t, get_fd, int,
	private_tun_device_t *this)
{
	return this->wake[0];
}

METHOD(tun_device_t, destroy, void,
	private_tun_device_t *this)
{
	if (this->waiter)
	{
		SetEvent(this->quit);
		WaitForSingleObject(this->waiter, INFINITE);
		CloseHandle(this->waiter);
	}
	if (this->session)
	{
		wintun.EndSession(this->session);
	}
	if (this->adapter)
	{
		wintun.CloseAdapter(this->adapter);
	}
	if (this->quit)
	{
		CloseHandle(this->quit);
	}
	if (this->drained)
	{
		CloseHandle(this->drained);
	}
	if (this->wake[0] != -1)
	{
		closesocket(this->wake[0]);
		closesocket(this->wake[1]);
	}
	DESTROY_IF(this->address);
	free(this);
}

/*
 * Described in header
 */
tun_device_t *tun_device_create(const char *name_tmpl)
{
	private_tun_device_t *this;
	WCHAR wname[WINTUN_NAME_MAX];
	u_long nonblock = 1;

	if (!InitOnceExecuteOnce(&wintun_once, wintun_load, NULL, NULL))
	{
		DBG1(DBG_LIB, "Wintun is not available");
		return NULL;
	}

	INIT(this,
		.public = {
			.read_packet = _read_packet,
			.write_packet = _write_packet,
			.get_mtu = _get_mtu,
			.set_mtu = _set_mtu,
			.get_name = _get_name,
			.get_fd = _get_fd,
			.set_address = _set_address,
			.get_address = _get_address,
			.up = _up,
			.destroy = _destroy,
		},
		.wake = { -1, -1 },
	);

	/* one adapter per daemon: the template's index is always 0 */
	snprintf(this->name, sizeof(this->name), name_tmpl ?: "tun%d", 0);
	if (!MultiByteToWideChar(CP_UTF8, 0, this->name, -1, wname, countof(wname)))
	{
		destroy(this);
		return NULL;
	}
	this->adapter = wintun.CreateAdapter(wname, L"CloisonOS", NULL);
	if (!this->adapter)
	{
		DBG1(DBG_LIB, "creating Wintun adapter %s failed: %u", this->name,
			 GetLastError());
		destroy(this);
		return NULL;
	}
	wintun.GetAdapterLUID(this->adapter, &this->luid);
	this->session = wintun.StartSession(this->adapter, WINTUN_RING_CAPACITY);
	if (!this->session)
	{
		DBG1(DBG_LIB, "starting Wintun session on %s failed: %u", this->name,
			 GetLastError());
		destroy(this);
		return NULL;
	}
	this->read_event = wintun.GetReadWaitEvent(this->session);

	if (socketpair(AF_INET, SOCK_STREAM, 0, this->wake) != 0 ||
		ioctlsocket(this->wake[0], FIONBIO, &nonblock) != 0)
	{
		DBG1(DBG_LIB, "creating wake-up socket pair for %s failed", this->name);
		destroy(this);
		return NULL;
	}
	this->quit = CreateEventW(NULL, TRUE, FALSE, NULL);
	this->drained = CreateEventW(NULL, FALSE, FALSE, NULL);
	if (!this->quit || !this->drained)
	{
		destroy(this);
		return NULL;
	}
	this->waiter = CreateThread(NULL, 0, waiter_thread, this, 0, NULL);
	if (!this->waiter)
	{
		destroy(this);
		return NULL;
	}
	DBG1(DBG_LIB, "created Wintun adapter %s", this->name);
	return &this->public;
}
