# Routes owned by this host.
{
  # nginx serves the static files on port 80; Caddy carries the wildcard
  # certificate and forwards here.
  "courses.puccia.org" = "10.0.46.224:80";
}
