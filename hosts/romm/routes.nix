# Routes owned by this host.
{
  # nginx from the RomM module listens on 80 and terminates nothing: Caddy
  # carries the wildcard certificate and forwards here.
  "romm.puccia.org" = "10.0.46.240:80";
}
