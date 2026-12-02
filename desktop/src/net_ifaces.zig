//! Enumerates non-loopback IPv4 addresses of the local machine.
//!
//! Windows uses GetAdaptersAddresses from iphlpapi.dll (loaded at runtime so no
//! import library is needed). POSIX systems use getifaddrs from libc.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const Ipv4 = [4]u8;

pub const Error = error{
    Unsupported,
    EnumerationFailed,
    LibraryNotFound,
    SymbolNotFound,
    OutOfMemory,
};

pub fn collect(gpa: Allocator) Error![]Ipv4 {
    var list: std.ArrayList(Ipv4) = .empty;
    errdefer list.deinit(gpa);

    switch (builtin.os.tag) {
        .windows => try collectWindows(gpa, &list),
        else => {
            if (builtin.link_libc) {
                try collectPosix(gpa, &list);
            } else {
                return error.Unsupported;
            }
        },
    }

    return list.toOwnedSlice(gpa);
}

fn addUnique(list: *std.ArrayList(Ipv4), gpa: Allocator, addr: Ipv4) !void {
    if (!isUsable(addr)) return;
    for (list.items) |existing| {
        if (std.mem.eql(u8, &existing, &addr)) return;
    }
    try list.append(gpa, addr);
}

fn isUsable(addr: Ipv4) bool {
    if (addr[0] == 0) return false; // unspecified
    if (addr[0] == 127) return false; // loopback
    if (addr[0] >= 224) return false; // multicast / reserved / broadcast
    return true;
}

// ---------------------------------------------------------------------------
// Windows
// ---------------------------------------------------------------------------

const windows = std.os.windows;
const PVOID = windows.PVOID;

const Sockaddr = extern struct {
    family: u16,
    data: [14]u8,
};

const SocketAddress = extern struct {
    lpSockaddr: ?*const Sockaddr,
    iSockaddrLength: i32,
};

const IpAdapterUnicastAddress = extern struct {
    Length: u32,
    Flags: u32,
    Next: ?*IpAdapterUnicastAddress,
    Address: SocketAddress,
};

const IpAdapterAddresses = extern struct {
    Length: u32,
    IfIndex: u32,
    Next: ?*IpAdapterAddresses,
    AdapterName: ?[*:0]u8,
    FirstUnicastAddress: ?*IpAdapterUnicastAddress,
    FirstAnycastAddress: ?*anyopaque,
    FirstMulticastAddress: ?*anyopaque,
    FirstDnsServerAddress: ?*anyopaque,
    DnsSuffix: ?[*:0]u16,
    Description: ?[*:0]u16,
    FriendlyName: ?[*:0]u16,
    PhysicalAddress: [8]u8,
    PhysicalAddressLength: u32,
    Flags: u32,
    Mtu: u32,
    IfType: u32,
    OperStatus: u32,
};

const GetAdaptersAddressesFn = *const fn (
    family: u32,
    flags: u32,
    reserved: ?*anyopaque,
    addresses: ?*IpAdapterAddresses,
    size: *u32,
) callconv(.winapi) u32;

const af_unspec: u32 = 0;
const if_oper_status_up: u32 = 1;
const if_type_software_loopback: u32 = 24;
const if_type_tunnel: u32 = 131;

fn loadGetAdaptersAddresses() Error!GetAdaptersAddressesFn {
    var lib: PVOID = undefined;
    var lib_name = windows.UNICODE_STRING.init(&.{
        'i', 'p', 'h', 'l', 'p', 'a', 'p', 'i', '.', 'd', 'l', 'l',
    });
    switch (windows.ntdll.LdrLoadDll(null, null, &lib_name, &lib)) {
        .SUCCESS => {},
        else => return error.LibraryNotFound,
    }

    var proc: PVOID = undefined;
    var proc_name = windows.ANSI_STRING.init(&.{
        'G', 'e', 't', 'A', 'd', 'a', 'p', 't', 'e', 'r', 's',
        'A', 'd', 'd', 'r', 'e', 's', 's', 'e', 's',
    });
    switch (windows.ntdll.LdrGetProcedureAddress(lib, &proc_name, 0, &proc)) {
        .SUCCESS => {},
        else => return error.SymbolNotFound,
    }

    return @ptrCast(@alignCast(proc));
}

fn collectWindows(gpa: Allocator, list: *std.ArrayList(Ipv4)) Error!void {
    const get_adapters_addresses = try loadGetAdaptersAddresses();

    // Skip anycast, multicast, DNS server and friendly-name data.
    const flags: u32 = 0x2 | 0x4 | 0x8 | 0x20;

    var size: u32 = 15 * 1024;
    var buf = try gpa.alignedAlloc(u8, .of(IpAdapterAddresses), size);
    defer gpa.free(buf);

    var attempts: usize = 0;
    while (true) : (attempts += 1) {
        const rc = get_adapters_addresses(
            af_unspec,
            flags,
            null,
            @ptrCast(@alignCast(&buf[0])),
            &size,
        );
        if (rc == 0) break;
        // ERROR_BUFFER_OVERFLOW: the OS filled in the required size.
        if (rc == 111 and attempts < 3) {
            const new_buf = try gpa.alignedAlloc(u8, .of(IpAdapterAddresses), size);
            gpa.free(buf);
            buf = new_buf;
            continue;
        }
        return error.EnumerationFailed;
    }

    var adapter: ?*IpAdapterAddresses = @ptrCast(@alignCast(&buf[0]));
    while (adapter) |a| : (adapter = a.Next) {
        if (a.OperStatus != if_oper_status_up) continue;
        if (a.IfType == if_type_software_loopback) continue;
        if (a.IfType == if_type_tunnel) continue;

        var unicast = a.FirstUnicastAddress;
        while (unicast) |u| : (unicast = u.Next) {
            const sa = u.Address.lpSockaddr orelse continue;
            if (sa.family != 2) continue; // AF_INET
            // sockaddr_in: family(2) port(2) address(4)
            const addr = Ipv4{ sa.data[2], sa.data[3], sa.data[4], sa.data[5] };
            try addUnique(list, gpa, addr);
        }
    }
}

// ---------------------------------------------------------------------------
// POSIX
// ---------------------------------------------------------------------------

const PosixIfAddrs = extern struct {
    next: ?*PosixIfAddrs,
    name: ?[*:0]const u8,
    flags: c_uint,
    addr: ?*const anyopaque,
    netmask: ?*const anyopaque,
    ifu_dstaddr: ?*const anyopaque,
    data: ?*anyopaque,
};

extern "c" fn getifaddrs(ifap: *?*PosixIfAddrs) c_int;
extern "c" fn freeifaddrs(ifa: ?*PosixIfAddrs) void;

const iff_up: c_uint = 0x1;
const iff_loopback: c_uint = 0x8;

fn posixFamily(sa: *const anyopaque) u16 {
    return switch (builtin.os.tag) {
        .macos,
        .ios,
        .tvos,
        .watchos,
        .visionos,
        .maccatalyst,
        .driverkit,
        .freebsd,
        .netbsd,
        .openbsd,
        .dragonfly,
        .haiku,
        => @as(*const [2]u8, @ptrCast(sa))[1],
        else => @as(*const u16, @ptrCast(@alignCast(sa))).*,
    };
}

fn collectPosix(gpa: Allocator, list: *std.ArrayList(Ipv4)) Error!void {
    var head: ?*PosixIfAddrs = null;
    if (getifaddrs(&head) != 0) return error.EnumerationFailed;
    defer freeifaddrs(head);

    var it = head;
    while (it) |ifa| : (it = ifa.next) {
        if ((ifa.flags & iff_up) == 0) continue;
        if ((ifa.flags & iff_loopback) != 0) continue;

        const sa = ifa.addr orelse continue;
        if (posixFamily(sa) != 2) continue; // AF_INET

        // sockaddr_in address bytes live at offset 4 on both Linux and BSD.
        const raw: [*]const u8 = @ptrCast(sa);
        const addr = Ipv4{ raw[4], raw[5], raw[6], raw[7] };
        try addUnique(list, gpa, addr);
    }
}
