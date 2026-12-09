# Windows build VM setup (Linux)

The REX/M2EX auto-build tool compiles the games with the Microsoft C++ toolchain
(Visual Studio 2026 Build Tools, Windows 11 SDK, vcpkg, MSBuild). The Linux host
cannot host that toolchain directly, so the build runs inside a **Windows 11
guest** on the same machine and the finished packages are copied back over SSH.

This guide explains what you need, how the tool helps you set the VM up, and how
to verify it. You do **not** have to type much: the Build Manager and
`SETUP-AND-START.sh` offer the same steps with desktop dialogs.

Everything here runs on the Linux host except the Windows installation and the
toolchain provisioning, which happen inside the guest.

---

## 1. What you need

| Resource | Minimum | Recommended | Notes |
| --- | --- | --- | --- |
| VM manager | VirtualBox 7.x | VirtualBox 7.x | The tool creates and drives VirtualBox VMs; VMware, KVM/QEMU (libvirt) and GNOME Boxes are detected but not managed. |
| Windows 11 ISO | Windows 11 x64 | Windows 11 x64 | ~6.5 GiB download, **user-supplied**: the tool never downloads Windows. Any official Windows 11 x64 English ISO works. |
| VM disk | 80 GiB sparse VDI | 80 GiB sparse VDI | Sparse, so it only grows as the guest writes; plan for ~60 GiB of use. |
| Guest free space | 20 GiB free inside Windows | 60 GiB+ | `MIN_GUEST_FREE_GB` in `pipeline/config.env` (default 20 GiB) is the build preflight minimum. |
| Host free space | ~80 GiB in the VM folder's filesystem | 100+ GiB | VM disk growth + snapshots; the Windows ISO also needs ~6.5 GiB somewhere. |
| Host RAM | 8 GiB | 16+ GiB | VM memory: 8-12 GiB (12 GiB default when the host allows). |
| vCPU | 4 | 8 | Leave 2+ host cores for Linux. |
| Guest prerequisites | Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg | same | ~9 GiB download / ~23 GiB installed inside Windows (from `build-guide/BUILD-GUIDE.md`). The source and build trees need room on top. |
| Time | Windows install 30-60 minutes | same | Provisioning + the first build take another 30-60+ minutes. |

The space figures are conservative on purpose: VirtualBox keeps the base disk,
snapshots and the running differencing images on the VM folder filesystem, and
the Windows toolchain is large.

---

## 2. Check what you already have

From the tool folder:

```bash
bash launcher/m2tw-vm-setup.sh check          # read-only report
bash launcher/m2tw-vm-setup.sh plan           # requirements + free-space estimate
```

`check` reports the CPU virtualization support (VT-x/AMD-V, /dev/kvm), the VM
managers it found (VirtualBox, VMware Workstation/Player, KVM/QEMU with libvirt,
GNOME Boxes) and whether the build VM is registered. `plan` prints the full
requirement and free-space estimate shown above, using the package sizes from
`launcher/m2tw-deps.sh`.

The Build Manager's **Dependencies** tab and `SETUP-AND-START.sh` show the same
information with dialogs and offer the next step for you.

### Installing VirtualBox

VirtualBox is the recommended manager. The tool installs it for you through the
same dependency helper it uses for the other host tools, after asking:

```bash
bash launcher/m2tw-vm-setup.sh install-manager      # asks first
bash launcher/m2tw-deps.sh install --yes --profile host --only virtualbox
```

On Debian/Ubuntu/Linux Mint that is the `virtualbox` package; on Arch/CachyOS
the helper uses `pacman -S virtualbox`. After installing, log out and back in
(or reboot) so the `vboxdrv` kernel module is loaded — VirtualBox refuses to
start VMs until it is. If you prefer the package manager by hand, install
VirtualBox 7.x from your distribution or the official Oracle repository; the
tool detects whichever VirtualBox ends up on `PATH`.

Other managers are detection-only: the build pipeline drives `VBoxManage`, so a
VMware or KVM guest cannot be used by the auto-build tool (see
`build-guide/BUILD-GUIDE.md` if you want to build manually in another manager).

---

## 3. Two ways to set the VM up

### 3a. Assisted path (recommended, few commands)

```bash
bash launcher/m2tw-vm-setup.sh setup
```

The wizard asks for permission first, then:

1. checks the host, the manager and the build VM (read-only);
2. offers to install VirtualBox if it is missing (VirtualBox recommended);
3. offers to create the **VM shell** and prints this guide;
4. never starts the VM, never installs Windows and never downloads the ISO.

You can also run only the shell creation:

```bash
bash launcher/m2tw-vm-setup.sh create-vm --dry-run              # show the exact VBoxManage lines
bash launcher/m2tw-vm-setup.sh create-vm --iso "$HOME/Downloads/Windows11.iso"
```

`create-vm` creates, after confirmation or `--yes`:

- a VirtualBox VM named `windows11` (`M2TW_VM_NAME` / `pipeline/config.env`
  `VM_NAME` override the name);
- an 80 GiB sparse VDI in `$HOME/.local/share/m2tw-vms`
  (`M2TW_VM_DIR` overrides the folder);
- a SATA controller with the VDI at port 0 and your Windows 11 ISO in the DVD
  drive at port 1, EFI + TPM 2.0, NAT networking and an SSH port-forward
  `127.0.0.1:2222 -> guest:22`;
- the manual Windows-install and provisioning steps.

It refuses to create when VirtualBox is missing, the VM name is already
registered, the ISO is missing or the free-space preflight fails (the disk size
plus the ISO plus a host reserve must fit; `--force` overrides). It never runs
`startvm`/`controlvm` — starting the VM and installing Windows is your choice
and stays manual.

**Then, by hand inside the VirtualBox window:**

1. Start the VM and install Windows 11 x64 from the attached ISO (boot order is
   DVD first; press a key at "Press any key to boot from CD or DVD"). Choose
   Windows 11 Pro.
2. Install the VirtualBox Guest Additions (Devices -> Insert Guest Additions CD
   image) and enable **OpenSSH Server** in Windows (Settings -> Apps ->
   Optional features, or the OpenSSH Server MSI).
3. On the Linux host create the key-only SSH identity the pipeline expects and
   add the public key to the guest user:
   `ssh-keygen -t ed25519 -f ~/.ssh/m2tw_vm -N ""`
   then put `~/.ssh/m2tw_vm.pub` into the guest's
   `C:\Users\<user>\.ssh\authorized_keys` (for an administrator account use
   `C:\ProgramData\ssh\administrators_authorized_keys`).
4. Provision the build toolchain in the guest with
   `pipeline/PROVISION-BUILD.md` / `pipeline/guest/provision-and-build.ps1`
   (Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg).
5. Take a clean snapshot of the provisioned guest and verify (section 5).

### 3b. Manual path (VirtualBox GUI)

If you prefer to create everything yourself:

1. Install VirtualBox 7.x (section 2).
2. VirtualBox Manager -> **New**: name `windows11`, type *Microsoft Windows*,
   version *Windows 11 (64-bit)*; 8 GiB+ RAM (12 GiB with a 16 GiB+ host);
   4-8 vCPUs; a dynamically allocated 80 GiB VDI on a filesystem with 100+ GiB
   free.
3. **Settings -> System**: enable EFI and TPM 2.0.
   **Settings -> Network**: Adapter 1 = NAT.
   **Settings -> Storage**: attach your Windows 11 x64 ISO to the SATA DVD
   drive.
4. Install Windows 11, the Guest Additions and OpenSSH Server; add the host's
   public key as in 3a.3.
5. **Settings -> Network -> Adapter 1 -> Advanced -> Port Forwarding**: add
   `rex-ssh`, TCP, host `127.0.0.1` port `2222`, guest port `22`.
6. Provision the toolchain with `pipeline/PROVISION-BUILD.md` and
   `pipeline/guest/provision-and-build.ps1`, then take a snapshot.

The detailed Windows build recipe — toolchain components, vcpkg, MSBuild
command lines and build configurations — is `build-guide/BUILD-GUIDE.md`
(section 2 "VM sizing" is the source of the figures above and the manual path
is the fallback reference in that guide).

---

## 4. After Windows is installed

- **Toolchain:** `pipeline/PROVISION-BUILD.md` (run from the Linux host or
  inside the guest) installs Visual Studio 2026 Build Tools, the Windows 11 SDK
  and vcpkg. The minimal build-only profile is enough for the auto builder; the
  repository-README parity profile is larger and only needed when you also work
  on the code in the IDE.
- **SSH:** the pipeline is key-only: `~/.ssh/m2tw_vm` on the host, the public
  key in the guest, NAT forward on port 2222 (`SSH_HOST`/`SSH_PORT` in
  `pipeline/config.env`). `pipeline/rex-vm.sh start` re-adds the runtime NAT
  rule when it starts the VM.
- **Snapshots:** take a clean snapshot after provisioning and before Windows
  updates or toolchain changes, so a broken environment can be rolled back.
- **Paths in the guest:** the pipeline uses `F:\m2tw` (source) and `F:\m2tw-ci`
  (CI root) by default; use another data volume with enough free space if the
  guest has no `F:`.
- **Never install games or published builds in the VM.** Builds are published on
  the Linux host and installed into game folders there (never into Steam
  libraries). The VM is a build machine only.

---

## 5. How to verify

```bash
bash launcher/m2tw-vm-setup.sh check              # host + manager + build VM ready?
bash launcher/m2tw-vm-setup.sh plan               # requirements + free space
bash pipeline/rex-vm.sh status                    # VM state, SSH key, NAT forwards
m2tw-latest-build --vm-check                      # read-only VM check from the launcher
m2tw-latest-build --dry-run                       # validate a build without starting it
```

When `check` exits 0, a usable manager and the build VM are present. When the VM
is powered off, `m2tw-latest-build --vm-check` and `pipeline/rex-vm.sh status`
still report it correctly (both are read-only). The first real build is
`m2tw-latest-build --branch 2022` (or press **Build** in the Build Manager).

The launcher/`SETUP-AND-START.sh` integration calls the wizard with
`M2TW_VM_SETUP=auto|1|0`: `auto` asks before checking, `1` answers yes (passed
`--yes`, for automation only), `0` prints this guide without probing. A declined
or skipped wizard never blocks a build — it warns with the exact manual command
instead.

---

## 6. Safety notes

- The tool **never starts the VM**, never installs Windows and **never downloads
  the Windows ISO**; you supply the ISO and run the Windows installer.
- `install-manager` never runs a package manager without asking (or `--yes`).
- `check`/`plan` only run read-only probes: `VBoxManage --version`,
  `VBoxManage list vms`, `VBoxManage showvminfo NAME --machinereadable`,
  `virsh --version`, `/proc`, `/dev/kvm`, `nproc` and `df`. Every VBoxManage
  call is time-limited and captured through a temp file.
- The VMware and GNOME Boxes GUI binaries are never executed by the tool.
- Nothing is written outside a temporary directory, except the VM files
  `create-vm` creates in `M2TW_VM_DIR` after you confirm.
- Snapshots are recommended before Windows updates and toolchain changes.
- Keep the tool folder shareable: VM disks, ISOs, SSH keys, logs and personal
  paths stay outside it (share kits exclude them).
