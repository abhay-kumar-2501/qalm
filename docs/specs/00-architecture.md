# 00. Architecture

## 1. Decisions

| Decision | Choice | Alternatives considered | Why |
|---|---|---|---|
| Language | Rust (`no_std` kernel, small amounts of assembly) | C, C++ subset, Zig, Ada/SPARK | Memory safety without a garbage collector; bare-metal aarch64 targets are supported by the stable toolchain; one language from kernel to apps; Asahi's Rust GPU driver shows it works for reverse-engineered hardware. Zig is not yet stable. C and C++ give up the main defence against the bug class that dominates kernel CVEs |
| Kernel type | Capability-based microkernel | Monolithic, hybrid (XNU/NT style) | See section 2 |
| Page size | 16K everywhere, including QEMU | 4K on QEMU, 16K on Apple | Apple's IOMMU (DART) is 16K-only. One page size removes a class of "works in the emulator only" bugs |
| Capability model | Per-process handle tables with rights, badges and a kernel derivation tree for revocation | seL4 CNode trees and untyped memory; Zircon handles without revocation | Handles are simple to program against. Revocation is required for agent grants. Untyped-memory retyping is elegant but costly to build tooling around |
| IPC | Synchronous call/reply endpoints with direct thread switch, asynchronous notifications, shared-memory rings for bulk data | Asynchronous channels only | Synchronous call is the fast path for the many small request/response exchanges a microkernel makes; rings avoid per-operation IPC for block I/O, network packets and display buffers |
| Interface definition | One IDL (MIDL) with generated Rust and C bindings | Hand-written message structs | Every service, every Port and every Claude tool schema comes from the same source |
| Paths | Resolved in user space against a per-process namespace table | Kernel VFS | The kernel has no notion of files. Sandboxing is the absence of a table entry |
| Native API | Avionics' own, not POSIX | POSIX as the native API | POSIX assumes ambient authority (global paths, uid). A POSIX library exists as a port layer (spec 09) |
| Drivers | User-space processes | In-kernel | Reverse-engineered drivers will be wrong often. Isolation and restart turn a hang or crash into a log line |

## 2. Why a microkernel, and what "hybrid" would have meant

A hybrid kernel would put drivers, the filesystem and the network stack in kernel mode for speed. Avionics does not, for three reasons specific to this project:

1. **Driver quality.** Apple hardware drivers are written from observation, not documentation. They will hang, misprogram devices and misread firmware messages. In user space each one is restartable and holds only its own MMIO, interrupt and IOMMU capabilities.
2. **The agent.** The Claude integration needs fine-grained, revocable authority over files, apps and settings. A capability kernel provides that mechanism for free. In a monolithic design it would be a second, parallel permission system.
3. **Team size.** A small kernel (target under 25,000 lines) can be understood and tested by one person.

Costs accepted: IPC overhead on every service call, more up-front interface design, and harder debugging across process boundaries. Mitigations: direct-switch IPC, shared-memory rings on hot paths, and co-locating tightly coupled drivers in one process (for example NVMe transport and the block cache) where an IPC hop between them would cost more than the isolation is worth.

What stays in the kernel: address spaces, threads, scheduling, IPC, capabilities, interrupt routing, timers, the IOMMU, CPU power state, and (later) the hypervisor core. Nothing else.

## 3. Layers

```
+--------------------------------------------------------------------------+
| Apps: Terminal, Files, Editor, Browser, Settings, third-party            |
+--------------------------------------------------------------------------+
| Shell | Ports bus (portd) | Claude (agentd, claude-gw)                   |
+--------------------------------------------------------------------------+
| compositor | inputd | audiod | netd | mfs | indexd | pkgd | updated      |
| permd | keyd | logd | powerd                                             |
+--------------------------------------------------------------------------+
| devmgr + driver processes (virtio, NVMe/ANS, DCP, MTP, SMC, USB, Wi-Fi)  |
+--------------------------------------------------------------------------+
| init (root task, service manager)                                        |
+--------------------------------------------------------------------------+
| mk: threads, address spaces, IPC, capabilities, IRQ, timers, IOMMU       |
+--------------------------------------------------------------------------+
| Platform: QEMU virt (GICv3, PL011, virtio) or Apple (AIC, S5L UART, ...) |
+--------------------------------------------------------------------------+
```

## 4. System services

| Service | Responsibility | Holds | Restartable |
|---|---|---|---|
| `init` | Root task. Receives all initial capabilities from the kernel, starts services from a manifest, hands each its capabilities, supervises and restarts | Everything at boot; delegates and keeps only supervision handles | No (its death is a system panic) |
| `devmgr` | Reads the device tree, matches drivers, spawns each driver with its MMIO, IRQ and IOMMU capabilities | Device capabilities | Yes |
| drivers | One process per device or tightly coupled group | Their device only | Yes |
| `mfs` | Filesystem server: objects, attributes, indexes, queries, snapshots | Block device endpoint | Yes (clients reconnect; open handles are re-validated by object ID) |
| `indexd` | Full-text and content metadata extraction, run in sandboxed extractor processes | Read access granted per volume | Yes |
| `netd` | TCP/IP, DNS, DHCP, per-app flow policy | Network device endpoints | Yes (connections drop) |
| `inputd` | HID parsing, key mapping, gesture recognition | Input device endpoints | Yes |
| `compositor` | Scene, surfaces, output, trusted UI layer, input routing | Display and `inputd` endpoints | Yes (clients re-attach surfaces) |
| `audiod` | Mixing, routing, per-app volume | Audio device endpoints | Yes |
| `powerd` | Battery, thermal governor, sleep, lid, power button | SMC and CPU power capabilities | Yes |
| `permd` | Grant store and policy: which principal holds which durable capability; drives consent UI through the compositor | Grant database | Yes |
| `keyd` | Secret storage and cryptographic operations without key export | Key store file | Yes |
| `portd` | Registry and broker for Ports | Port registrations | Yes |
| `agentd` | Claude agent loop, tool dispatch, effect policy, audit | Per-session grants only | Yes |
| `claude-gw` | The only process with network access to the API host and use of the API key | One network capability, one key handle | Yes |
| `pkgd` | Package install, verification, removal | Package store directory | Yes |
| `updated` | System generation download, verify, stage | System volume snapshot capability | Yes |
| `logd` | Structured log and audit sink, append-only | Log directory | Yes |
| `shell` | Desktop, panels, launcher, window management policy | Compositor shell-role capability | Yes |

## 5. Capability flow

Two levels, one mechanism:

- **Kernel objects** (memory, threads, endpoints, IRQs): the kernel checks the handle's type and rights on every syscall.
- **Service objects** (a file, a directory, a window, a Port, a setting subtree): represented as an endpoint capability whose badge identifies the object inside the server. The server checks the badge and the rights it encoded when minting. Passing the endpoint passes the authority.

A process's world is the set of handles it holds. At spawn it receives a bootstrap message containing a namespace table (path prefix to directory capability), a service table (interface name to endpoint) and its arguments. There are no global lookups: a service the process was not given does not exist for it.

Worked example, opening a document from a sandboxed editor:

1. Editor calls `picker.open` on the compositor's trusted-UI endpoint (every GUI app has this).
2. The compositor draws the picker in its own layer; the user selects a file.
3. The compositor asks `mfs` to mint a read/write file capability for that object and transfers it to the editor.
4. `permd` records a durable grant (editor, object ID, rights) so the editor's "recent files" still work after restart.
5. The editor never saw the directory and cannot enumerate siblings.

## 6. IPC conventions

All service interfaces are defined in MIDL (`.midl` files, one per protocol). The wire format and kernel message layout are in spec 02 section 5.

| Rule | Detail |
|---|---|
| Protocol identity | 32-bit ID = truncated hash of `name` and major version. A server rejects unknown IDs |
| Evolution | Methods and fields are append-only within a major version. Removed items leave tombstones |
| Errors | Every reply starts with a 32-bit status. Zero is success. Negative values are the system error set (spec 02 section 8); positive values are protocol-specific |
| Bulk data | Never inline above 4032 bytes. Pass a memory object capability with offset and length |
| Streams | Shared-memory single-producer single-consumer rings with a notification for wake-up |
| Timeouts | Every blocking call takes a deadline. Clients must tolerate `E_PEER_CLOSED` and reconnect |
| Blocking | A UI thread never makes a synchronous call to a service that can block on I/O; the toolkit enforces this by type |

## 7. Boot sequence (all platforms)

1. Platform loader enters the kernel with a flattened device tree pointer in `x0` and a boot filesystem image (bootfs) located via the device tree's `chosen` node.
2. `mk` initialises memory, interrupts, timers, secondary CPUs; creates the root task from `init` in bootfs; gives it capabilities for all remaining physical memory, all device MMIO regions, all IRQs, and the bootfs memory object.
3. `init` starts `logd`, `devmgr`, storage driver, `mfs`; selects the system generation (spec 10); mounts it read-only; starts the remaining services from that generation.
4. `compositor` and `shell` start; login unlocks `keyd` and the user volume.

## 8. Source tree

```
avionics/
  kernel/          mk
  lib/             avionics-sys (raw syscalls), avionics-rt (runtime), avionics-idl, avionics-std port, avionics-ui, avionics-render
  idl/             *.midl protocol definitions
  services/        init, devmgr, mfs, netd, inputd, compositor, ...
  drivers/         virtio/*, apple/*, usb/*
  apps/            terminal, files, editor, settings, monitor
  hw/              device trees: qemu-virt (generated), apple/*.dts
  tools/           xtask, mkbootfs, midlc, mfs-fsck, installer
  docs/
```

## 9. Cross-cutting requirements

| Topic | Requirement |
|---|---|
| Unsafe Rust | Allowed only in `kernel/arch`, MMIO accessors, and FFI shims. Every `unsafe` block carries a safety comment; CI counts them per crate and fails on unreviewed growth |
| Panics | Kernel panic halts with a register and stack dump on the UART and, when available, the screen. A service panic is caught by `init`, logged, and the service restarted with backoff |
| Testing | Host-side unit tests for all portable logic; QEMU integration tests driven over the serial console; fuzzers for IDL decoding, MFS on-disk parsing, HID and network input |
| Determinism | Kernel and services build reproducibly from a pinned toolchain |
| Observability | Every IPC protocol can be traced by a debugger holding the target's debug capability. No other process can observe another's messages |
| Time | Monotonic clock from the architected timer; wall clock from RTC or network, never used for ordering |
