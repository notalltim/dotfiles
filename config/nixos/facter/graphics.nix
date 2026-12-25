{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  inherit (lib)
    any
    elem
    filter
    fromHexString
    mkDefault
    mkEnableOption
    mkForce
    mkIf
    mkMerge
    mkOverride
    optional
    optionalAttrs
    ;

  report = config.hardware.facter.report;
  gpus = report.hardware.graphics_card or [ ];
  cpus = report.hardware.cpu or [ ];

  # PCI vendor IDs
  vendorAmd = 4098; # 0x1002
  vendorNvidia = 4318; # 0x10de
  vendorIntel = 32902; # 0x8086

  gpusByVendor = v: filter (g: (g.vendor.value or 0) == v) gpus;

  amdGpus = gpusByVendor vendorAmd;
  nvidiaGpus = gpusByVendor vendorNvidia;
  intelGpus = gpusByVendor vendorIntel;

  hasAmdGpu = amdGpus != [ ];
  hasNvidiaGpu = nvidiaGpus != [ ];
  hasIntelGpu = intelGpus != [ ];
  isHybridNvidia = hasNvidiaGpu && (hasIntelGpu || hasAmdGpu);

  # Convert sysfs PCI bus ID ("0000:01:00.0") to NVIDIA PRIME format ("PCI:1:0:0").
  sysfsBusIdToPrime =
    busId:
    let
      m =
        if builtins.isString busId then
          builtins.match "([0-9a-fA-F]+):([0-9a-fA-F]+):([0-9a-fA-F]+)\\.([0-9a-fA-F]+)" busId
        else
          null;
    in
    if m == null then
      null
    else
      let
        domain = fromHexString (builtins.elemAt m 0);
        bus = fromHexString (builtins.elemAt m 1);
        dev = fromHexString (builtins.elemAt m 2);
        func = fromHexString (builtins.elemAt m 3);
      in
      if domain == 0 then
        "PCI:${toString bus}:${toString dev}:${toString func}"
      else
        "PCI:${toString bus}@${toString domain}:${toString dev}:${toString func}";

  firstBusId =
    list: if list == [ ] then null else sysfsBusIdToPrime ((builtins.head list).sysfs_bus_id or null);

  nvidiaBusId = firstBusId nvidiaGpus;
  intelBusId = firstBusId intelGpus;
  amdgpuBusId = firstBusId amdGpus;

  # Pre-Turing NVIDIA GPUs (Kepler 0x0fc0..0x12ff, Maxwell 0x1300..0x17ff,
  # Pascal 0x1b00..0x1dff) do not support the open kernel module and require
  # legacy_580 on NixOS 26.11.
  hasPreTuringNvidia = any (
    g:
    let
      dev = g.device.value or 0;
    in
    dev >= 4032 && dev < 7680
  ) nvidiaGpus;

  # Intel CPU family/model checks for GuC firmware & OpenCL compute runtime
  intelCpus = filter (c: (c.vendor_name or "") == "GenuineIntel" && (c.family or 0) == 6) cpus;
  isIntelCoffeeLake = any (
    c:
    elem (c.model or 0) [
      142
      158
    ]
  ) intelCpus;
  isIntelLegacyCompute = any (
    c:
    let
      m = c.model or 0;
    in
    m > 0
    && (
      m < 140
      || elem m [
        142
        158
        165
        166
      ]
    )
  ) intelCpus;

  nvtopPkg =
    if isHybridNvidia then
      pkgs.nvtopPackages.full
    else if hasNvidiaGpu then
      pkgs.nvtopPackages.nvidia
    else if hasAmdGpu then
      pkgs.nvtopPackages.amd
    else if hasIntelGpu then
      pkgs.nvtopPackages.intel
    else
      null;

  cfg = config.baseline.facter.nvidia;
in
{
  options.baseline.facter.nvidia.batterySaverSpecialisation =
    mkEnableOption "battery-saver boot specialisation disabling the discrete NVIDIA GPU"
    // {
      default = config.hardware.facter.enable && isHybridNvidia && config.baseline.facter.isLaptop;
      defaultText = lib.literalExpression "hybrid NVIDIA GPU detected on a laptop chassis";
    };

  config = mkIf config.hardware.facter.enable (mkMerge [
    (mkIf (hasAmdGpu || hasIntelGpu || hasNvidiaGpu) {
      hardware.graphics.enable32Bit = mkDefault true;
      environment.systemPackages = optional (nvtopPkg != null) nvtopPkg;
    })

    # AMD GPU
    (mkIf (hasAmdGpu || config.hardware.facter.detected.graphics.amd.enable) (
      {
        hardware.amdgpu.initrd.enable = mkDefault true;
      }
      // optionalAttrs (options.baseline ? homeCommon) {
        # Hardware cursors are broken on AMD
        baseline.homeCommon.wayland.windowManager.hyprland.settings.config.cursor.no_hardware_cursors = 1;
      }
    ))

    # Intel iGPU (VA-API + OneVPL + OpenCL compute runtime)
    (mkIf hasIntelGpu {
      boot.kernelParams = optional isIntelCoffeeLake "i915.enable_guc=2";
      hardware.graphics = {
        extraPackages = [
          pkgs.intel-media-driver
          pkgs.vpl-gpu-rt
          (if isIntelLegacyCompute then pkgs.intel-compute-runtime-legacy1 else pkgs.intel-compute-runtime)
        ];
        extraPackages32 = [ pkgs.driversi686Linux.intel-media-driver ];
      };
    })

    # NVIDIA GPU
    (mkIf hasNvidiaGpu {
      services.xserver.videoDrivers = mkDefault [ "nvidia" ];

      hardware.nvidia = {
        modesetting.enable = mkDefault true;
        nvidiaSettings = mkDefault true;
        powerManagement = {
          enable = mkDefault false;
          finegrained = mkDefault false;
        };
        open = mkDefault (!hasPreTuringNvidia);
        package = mkIf hasPreTuringNvidia (mkDefault config.boot.kernelPackages.nvidiaPackages.legacy_580);
      };
    })

    # Hybrid NVIDIA PRIME offload (PCI bus IDs derived directly from facter.json)
    (mkIf isHybridNvidia {
      hardware.nvidia.prime = {
        nvidiaBusId = mkIf (nvidiaBusId != null) (mkDefault nvidiaBusId);
        intelBusId = mkIf (intelBusId != null) (mkDefault intelBusId);
        amdgpuBusId = mkIf (intelBusId == null && amdgpuBusId != null) (mkDefault amdgpuBusId);
        offload = {
          # Upstream nvidia.nix sets mkDefault false (prio 1000); use prio 990
          # so hybrid offload wins by default while host configs can still override.
          enable = mkOverride 990 true;
          enableOffloadCmd = mkDefault config.hardware.nvidia.prime.offload.enable;
        };
      };

      specialisation = mkIf cfg.batterySaverSpecialisation {
        battery-saver.configuration = {
          system.nixos.tags = [ "battery-saver" ];

          boot.extraModprobeConfig = ''
            blacklist nouveau
            options nouveau modeset=0
          '';

          boot.blacklistedKernelModules = [
            "nouveau"
            "nvidia"
            "nvidia_drm"
            "nvidia_modeset"
          ];

          services.udev.extraRules = ''
            # Remove NVIDIA USB xHCI Host Controller devices, if present
            ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x0c0330", ATTR{power/control}="auto", ATTR{remove}="1"

            # Remove NVIDIA USB Type-C UCSI devices, if present
            ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x0c8000", ATTR{power/control}="auto", ATTR{remove}="1"

            # Remove NVIDIA Audio devices, if present
            ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x040300", ATTR{power/control}="auto", ATTR{remove}="1"

            # Remove NVIDIA VGA/3D controller devices
            ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x03[0-9]*", ATTR{power/control}="auto", ATTR{remove}="1"
          '';

          hardware.nvidia = {
            prime.offload.enable = mkForce false;
            powerManagement = {
              enable = mkForce false;
              finegrained = mkForce false;
            };
          };
        };
      };
    })
  ]);
}
