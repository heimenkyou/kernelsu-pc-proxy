# Publish this PC's WLAN IPv4 to the pc.luowb.cn Lua endpoint.
# Runs under pythonw.exe from Windows Task Scheduler, so no console window flashes.
import ctypes
import ipaddress
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

# Even when the PC IP is unchanged, re-publish once per hour so a lost/reset server
# value self-heals without waiting for the next network change.
REFRESH_SECONDS = 3600
LOCALAPPDATA = os.environ.get("LOCALAPPDATA", os.path.expanduser(r"~\AppData\Local"))
CACHE_DIR = os.path.join(LOCALAPPDATA, "PcProxy")
CACHE_FILE = os.path.join(CACHE_DIR, "last-published-ip.txt")
TOKEN_FILE = os.path.join(CACHE_DIR, "write_token.txt")
URL_FILE = os.path.join(CACHE_DIR, "api_url.txt")
LOG_FILE = os.path.join(CACHE_DIR, "publisher.log")


def log(message):
    try:
        os.makedirs(CACHE_DIR, exist_ok=True)
        with open(LOG_FILE, "a", encoding="ascii", errors="replace") as fh:
            fh.write(time.strftime("%Y-%m-%d %H:%M:%S") + " " + message + "\n")
        if os.path.getsize(LOG_FILE) > 65536:
            with open(LOG_FILE, "r", encoding="ascii", errors="replace") as fh:
                lines = fh.readlines()[-200:]
            with open(LOG_FILE, "w", encoding="ascii", errors="replace") as fh:
                fh.writelines(lines)
    except Exception:
        pass


AF_INET = 2
GAA_FLAG_SKIP_ANYCAST = 0x0002
GAA_FLAG_SKIP_MULTICAST = 0x0004
GAA_FLAG_SKIP_DNS_SERVER = 0x0008
ERROR_BUFFER_OVERFLOW = 111
IF_TYPE_IEEE80211 = 71
IF_OPER_STATUS_UP = 1


class SOCKADDR_IN(ctypes.Structure):
    _fields_ = [
        ("sin_family", ctypes.c_ushort),
        ("sin_port", ctypes.c_ushort),
        ("sin_addr", ctypes.c_ubyte * 4),
        ("sin_zero", ctypes.c_ubyte * 8),
    ]


class SOCKET_ADDRESS(ctypes.Structure):
    _fields_ = [
        ("lpSockaddr", ctypes.c_void_p),
        ("iSockaddrLength", ctypes.c_int),
    ]


class IP_ADAPTER_UNICAST_ADDRESS(ctypes.Structure):
    pass


IP_ADAPTER_UNICAST_ADDRESS._fields_ = [
    ("Length", ctypes.c_ulong),
    ("Flags", ctypes.c_ulong),
    ("Next", ctypes.POINTER(IP_ADAPTER_UNICAST_ADDRESS)),
    ("Address", SOCKET_ADDRESS),
    ("PrefixOrigin", ctypes.c_int),
    ("SuffixOrigin", ctypes.c_int),
    ("DadState", ctypes.c_int),
    ("ValidLifetime", ctypes.c_ulong),
    ("PreferredLifetime", ctypes.c_ulong),
    ("LeaseLifetime", ctypes.c_ulong),
    ("OnLinkPrefixLength", ctypes.c_ubyte),
]


class IP_ADAPTER_ADDRESSES(ctypes.Structure):
    pass


IP_ADAPTER_ADDRESSES._fields_ = [
    ("Length", ctypes.c_ulong),
    ("IfIndex", ctypes.c_ulong),
    ("Next", ctypes.POINTER(IP_ADAPTER_ADDRESSES)),
    ("AdapterName", ctypes.c_char_p),
    ("FirstUnicastAddress", ctypes.POINTER(IP_ADAPTER_UNICAST_ADDRESS)),
    ("FirstAnycastAddress", ctypes.c_void_p),
    ("FirstMulticastAddress", ctypes.c_void_p),
    ("FirstDnsServerAddress", ctypes.c_void_p),
    ("DnsSuffix", ctypes.c_wchar_p),
    ("Description", ctypes.c_wchar_p),
    ("FriendlyName", ctypes.c_wchar_p),
    ("PhysicalAddress", ctypes.c_ubyte * 8),
    ("PhysicalAddressLength", ctypes.c_ulong),
    ("Flags", ctypes.c_ulong),
    ("Mtu", ctypes.c_ulong),
    ("IfType", ctypes.c_ulong),
    ("OperStatus", ctypes.c_int),
]


def get_wlan_ip():
    """Return WLAN IPv4 via Windows GetAdaptersAddresses (no subprocess)."""
    try:
        get_adapters = ctypes.windll.iphlpapi.GetAdaptersAddresses
        get_adapters.argtypes = [
            ctypes.c_ulong,
            ctypes.c_ulong,
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.POINTER(ctypes.c_ulong),
        ]
        get_adapters.restype = ctypes.c_ulong

        size = ctypes.c_ulong(15000)
        buf = None
        flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER
        for _ in range(4):
            buf = ctypes.create_string_buffer(size.value)
            ret = get_adapters(
                AF_INET,
                flags,
                None,
                ctypes.cast(buf, ctypes.c_void_p),
                ctypes.byref(size),
            )
            if ret == 0:
                break
            if ret != ERROR_BUFFER_OVERFLOW:
                return ""
        else:
            return ""

        fallback = ""
        node = ctypes.cast(buf, ctypes.POINTER(IP_ADAPTER_ADDRESSES))
        while node:
            adapter = node.contents
            is_wlan_name = (adapter.FriendlyName or "").strip().upper() == "WLAN"
            is_wireless = adapter.IfType == IF_TYPE_IEEE80211 and adapter.OperStatus == IF_OPER_STATUS_UP
            if is_wlan_name or is_wireless:
                unicast = adapter.FirstUnicastAddress
                while unicast:
                    sockaddr_ptr = unicast.contents.Address.lpSockaddr
                    if sockaddr_ptr:
                        sin = ctypes.cast(sockaddr_ptr, ctypes.POINTER(SOCKADDR_IN)).contents
                        if sin.sin_family == AF_INET:
                            ip = ".".join(str(b) for b in sin.sin_addr)
                            try:
                                ip = str(ipaddress.IPv4Address(ip))
                            except Exception:
                                ip = ""
                            if ip and not ip.startswith("169.254."):
                                if is_wlan_name:
                                    return ip
                                if not fallback:
                                    fallback = ip
                    unicast = unicast.contents.Next
            node = adapter.Next
        return fallback
    except Exception:
        return ""


def main():
    try:
        ip = get_wlan_ip()
        if not ip:
            return 0

        last = ""
        if os.path.exists(CACHE_FILE):
            with open(CACHE_FILE, "r", encoding="ascii", errors="ignore") as fh:
                last = fh.read().strip()
        if last == ip and "--force" not in sys.argv:
            try:
                age = time.time() - os.path.getmtime(CACHE_FILE)
            except OSError:
                age = REFRESH_SECONDS + 1
            if age < REFRESH_SECONDS:
                return 0

        if not os.path.exists(TOKEN_FILE):
            log("error: write token missing")
            return 1
        with open(TOKEN_FILE, "r", encoding="ascii", errors="ignore") as fh:
            token = fh.read().strip()
        if not token:
            log("error: write token empty")
            return 1

        if not os.path.exists(URL_FILE):
            log("error: api url missing")
            return 1
        with open(URL_FILE, "r", encoding="utf-8", errors="ignore") as fh:
            api_url = fh.read().strip()
        if not api_url.startswith("https://"):
            log("error: api url invalid")
            return 1

        opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),
            urllib.request.HTTPSHandler(context=ssl.create_default_context()),
        )
        request = urllib.request.Request(
            api_url,
            data=ip.encode("ascii"),
            method="PUT",
            headers={
                "X-Pc-Token": token,
                "Content-Type": "text/plain",
                "User-Agent": "PcProxyPublisher/1",
            },
        )
        try:
            with opener.open(request, timeout=10) as response:
                code = response.status
        except urllib.error.HTTPError as exc:
            log("error: upload http=%s" % exc.code)
            return 1
        except Exception as exc:
            log("error: upload %s" % exc)
            return 1

        if code not in (200, 204):
            log("error: upload http=%s" % code)
            return 1

        os.makedirs(CACHE_DIR, exist_ok=True)
        with open(CACHE_FILE, "w", encoding="ascii") as fh:
            fh.write(ip)
        log(("refreshed " if last == ip else "published ") + ip)
        return 0
    except Exception as exc:
        log("error: %s" % exc)
        return 1


if __name__ == "__main__":
    sys.exit(main())
