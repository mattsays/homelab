# Caddy routes for this service. Pure data: the caddy host imports this file.
# Left side: hostname. Right side: upstream as seen from the caddy container.
{
  "spools.puccia.org" = "10.0.46.200:7912";
}
