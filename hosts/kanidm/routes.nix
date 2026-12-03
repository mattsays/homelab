{
  # Kanidm terminates TLS with its own certificate, issued for this name; the
  # proxy forwards to the container by IP and sends the name as SNI so the
  # certificate chain verifies.
  "id.puccia.org" = {
    upstream = "https://10.0.46.212:8443";
    proxyOptions = ''
      transport http {
        tls_server_name id.puccia.org
      }
    '';
  };
}
