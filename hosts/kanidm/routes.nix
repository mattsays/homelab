{
  # Kanidm terminates TLS itself; Caddy terminates the real certificate and
  # skips verification on this hop only.
  "id.puccia.org" = {
    upstream = "https://10.0.46.212:8443";
    proxyOptions = ''
      transport http {
        tls_insecure_skip_verify
      }
    '';
  };
}
