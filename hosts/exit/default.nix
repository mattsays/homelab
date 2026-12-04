# The exit node. It advertises 0.0.0.0/0 and ::/0, and that preference lives in
# the state file copied from CT 110, together with the node identity — the
# tailnet side already approved this node and does not need to see it again.
{
  ...
}:
{
  services.tailscale = {
    enable = true;

    # ip_forward and the firewall rules an exit node needs. The advertise
    # flags are already in the state, so no `tailscale up` runs here.
    useRoutingFeatures = "server";
    openFirewall = true;
  };
}
