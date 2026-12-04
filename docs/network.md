# The public edge

Nothing behind Caddy is reachable from the internet. The proxy has no public
endpoint at all — its wildcard certificate is issued through ACME **DNS-01**
exactly because there is no HTTP challenge path to it.

What exists from outside are tunnels, and their entry points are a handful of
DNAT rules on the Proxmox node. Those rules are the whole public surface of the
lab, and they are **not** in the flake: the node runs Proxmox, not NixOS. They
live in `/etc/iptables/rules.v4`, loaded at boot by `netfilter-persistent`.

## What is exposed

The FritzBox forwards 443 (TCP and UDP) to the node's own address,
`192.168.1.87`; the node then decides by protocol and port who gets the packet.

| From | Protocol | To | What |
| --- | --- | --- | --- |
| `192.168.1.87:443` | TCP | `10.0.46.220:443` | VLESS + REALITY (XTLS Vision) |
| `192.168.1.87:443` | UDP | `10.0.46.220:443` | Hysteria 2 |
| `192.168.1.87:51820` | UDP | `10.0.46.221:51820` | WireGuard hub |

The same port number appearing twice is not a mistake: the DNAT matches the
protocol, so TCP and UDP are two independent rules. Both land on the same
container — one sing-box process, two inbounds — and they cannot collide,
because a port is only contested inside a single network namespace and then
only by the same protocol. It is also why a client can sit on one while the
other is rebuilt: the DNAT rule and the listener are independent.

REALITY answers a client that does not speak REALITY by forwarding the handshake
to `www.cloudflare.com:443`, its `dest`. A plain `curl` at the public address
therefore gets a Cloudflare certificate and a Cloudflare error, not a NixOS one.
That is the camouflage working, not a misconfiguration.

## The paired FORWARD rules

Every DNAT has an accept in `FORWARD`, written against the **translated**
address:

```
-A FORWARD -d 10.0.46.220/32 -i vmbr0 -p udp --dport 443 -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
-A FORWARD -s 10.0.46.220/32 -o vmbr0 -p udp --sport 443 -m conntrack --ctstate ESTABLISHED -j ACCEPT
```

If a cutover changes only the DNAT, packets are translated and then dropped: the
service looks broken from outside while it answers perfectly on the LAN. The
`--dport` in `FORWARD` is the port *after* translation (443), never the public
one, which is why these two lines can be written before a cutover and reused.

## Cutting a UDP endpoint over

Both endpoints run at once, on different addresses, and nothing collides: ports
only conflict inside the same network namespace.

1. Start the new container. It binds `443/udp` on its own IP; the public side
   still points at the old one.
2. Test it from inside the LAN — from another container, through a tunnel, or
   with a client that dials the internal address. Shadowrocket cannot do this
   from outside: it has a single tunnel, so selecting a node that lives behind
   the tunnel you are connected to does not work.
3. Change the destination in `/etc/iptables/rules.v4`, add the two `FORWARD`
   lines above, then:

   ```bash
   cp -a /etc/iptables/rules.v4 /etc/iptables/rules.v4.pre-cutover
   iptables-restore --test < /etc/iptables/rules.v4   # syntax, no effect
   netfilter-persistent reload
   ```

4. Stop the old container and take it out of autostart (`pct set <vmid> --onboot 0`),
   so a reboot does not resurrect a stale endpoint with an expired certificate.

Rollback is the same three commands with the backup, plus `pct start`. The
`FORWARD` rules of the old address are deliberately left in place until the
container is destroyed: they are inert and they make the rollback one step.

To rehearse a cutover without touching production, publish the new container on
a spare public port instead (a second DNAT on 4443 to `10.0.46.220:443`, plus
the matching rule on the router) and point the client at that port. That path
does require the router change; the internal test above does not.

## The DNS trap

The lab's dnsmasq is authoritative for `puccia.org` but has no SOA for it. A
resolver inside the lab therefore answers "no such zone" for the zone itself,
and ACME clients walk up a label until they find one — ending up asking
Cloudflare for a zone called `org`, which fails.

Both ACME consumers solve it the same way, with a public resolver of their own
instead of changing what the whole lab resolves: a `resolv-lego.conf` bind
mounted over `/etc/resolv.conf` in the `acme-order-renew-<name>` unit, plus
`dnsResolver = "1.1.1.1:53"`.

Hysteria 2 needs one more thing. Cloudflare takes about twenty seconds between
the API call that creates the `_acme-challenge` TXT record and that record being
served publicly; with `dnsAuthoritativePropagationCheck = false` lego skips the
wait, hands the order to Let's Encrypt, and gets `NXDOMAIN`. The check must stay
on, which the bind mount makes safe because the NS lookup also goes to 1.1.1.1.

## The third path

Tailscale is not part of the public edge and needs no DNAT: the containers join
the tailnet outbound. It is the fallback when both 443 tunnels are down, and it
resolves `*.puccia.org` only if the tailnet is told to — a split-DNS nameserver
for `puccia.org` pointing at `10.0.46.204`.

## Deploying the host that carries your own connection

`singbox` serves the tunnel the workstation is often connected through. Both
`deploy-rs` and `switch-to-configuration` restart it, so the SSH session the
deploy runs on dies in the middle of the activation, the confirmation never
arrives, and deploy-rs rolls the generation back — even though the activation
itself had succeeded.

Two ways out:

- deploy from a machine that reaches the container without going through the
  tunnel (something on the LAN, or the Proxmox console);
- or do the last step by hand, detached, so the drop does not kill it:

```bash
nix copy --to ssh://root@10.0.46.220 <toplevel>
# then, on the node, under setsid:
pct exec 220 -- /run/current-system/sw/bin/nix-env \
  -p /nix/var/nix/profiles/system --set <toplevel>
pct exec 220 -- /nix/var/nix/profiles/system/bin/switch-to-configuration switch
```

`pct exec` starts with a minimal `PATH`: every tool needs its absolute path
(`/run/current-system/sw/bin/…`), otherwise `nix-env` and `systemctl` "are not
found" and a guard script concludes the switch failed when it did not.

## Adding an endpoint

One rule per protocol and port, one `FORWARD` pair per destination, and a
client that understands the protocol. Nothing else: no Caddy route (Caddy is
internal), no DNS record beyond the public name the client dials.
