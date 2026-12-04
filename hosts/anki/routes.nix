{
  "anki.puccia.org" = {
    upstream = "10.0.46.216:8080";
    # Large initial uploads: the old route carried this too.
    proxyOptions = ''
      transport http {
        read_buffer 512k
      }
    '';
  };
}
