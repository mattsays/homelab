# Routes owned by this host.
{
  # nginx listens on port 80 and proxies to server-unix.py (127.0.0.1:5173).
  # Caddy carries the wildcard TLS certificate and forwards here.
  "chinese.puccia.org" = "10.0.46.226:80";
}
