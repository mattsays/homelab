# T3 Code serves its web client and API/WebSocket on one origin. Caddy must not
# buffer the streaming responses, or thread output and terminals arrive in
# chunks instead of live.
{
  "t3.puccia.org" = {
    upstream = "10.0.46.223:3773";
    proxyOptions = ''
      flush_interval -1
    '';
  };
}
