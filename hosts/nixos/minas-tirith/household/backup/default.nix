{ config, pkgs, ... }:
{
  assertions = [
    {
      assertion = config.networking.hostName == "minas-tirith";
      message = "The household backup module is specific to minas-tirith.";
    }
  ];

  systemd.services.household-backup = {
    description = "Encrypted private household backups";
    after = [
      "k3s.service"
      "zfs-mount.service"
    ];
    unitConfig.RequiresMountsFor = "/storage2/backup";
    path = [
      pkgs.age
      config.services.k3s.package
      pkgs.util-linux
      config.boot.zfs.package
    ];
    serviceConfig = {
      Type = "oneshot";
      User = "root";
      Group = "root";
      UMask = "0077";
      LimitCORE = 0;
      RuntimeDirectory = "household-backup";
      RuntimeDirectoryMode = "0700";
      ExecStart = "${pkgs.python3}/bin/python3 ${./backup.py}";
      TimeoutStartSec = "6h";
      Nice = 10;
      IOSchedulingClass = "idle";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      ReadWritePaths = [ "/storage2/backup" ];
      # RuntimeDirectory is writable under ProtectSystem=strict. Its plaintext
      # captures are removed even after a timeout; persistent storage gets age only.
    };
  };

  systemd.timers.household-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
  };
}
