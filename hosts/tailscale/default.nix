# The tailnet node. Its identity — the 100.x address and the name in the
# tailnet — is the state file copied from CT 123, so nothing has to be
# re-authenticated or re-approved.
{
  ...
}:
{
  services.tailscale = {
    enable = true;
    # tailscaled listens on 41641/udp for direct connections.
    openFirewall = true;
  };
}
