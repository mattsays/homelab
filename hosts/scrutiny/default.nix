# Disk health. The hub lives here; SMART collection does not: an unprivileged
# container cannot see the node's disks, so the collector still runs on the
# Proxmox node (cron) and posts to this API. Keep collector.enable = false.
#
# Scrutiny 0.10 still needs InfluxDB for the metrics; SQLite only holds the
# settings and the device list. The module runs both in this container. The
# SMART history starts empty and builds up from the collector.
{
  ...
}:
{
  services.scrutiny = {
    enable = true;

    # InfluxDB inside this container: no external dependency for the metrics.
    influxdb.enable = true;
    collector.enable = false;

    settings = {
      web.listen.port = 8080;
      log.level = "INFO";

      # The notification channel we already run ourselves.
      notify.urls = [ "ntfy://ntfy.puccia.org/scrutiny" ];
    };
  };

  networking.firewall.allowedTCPPorts = [ 8080 ];
}
