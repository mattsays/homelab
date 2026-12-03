# SearXNG, the instance dsh-free-search and the browser use.
#
# Nothing here is state: settings are generated at boot from this file, the
# favicon cache lives in /var/cache and is rebuilt. The only secret is the
# session/CSRF key, which must stay stable across restarts or every restart
# invalidates open sessions.
{
  config,
  ...
}:
{
  services.searx = {
    enable = true;

    # The settings file is generated with envsubst, so $SEARXNG_SECRET below is
    # filled from this environment file instead of ending up in the store.
    environmentFile = config.sops.templates."searxng.env".path;

    settings = {
      use_default_settings = true;

      general = {
        instance_name = "puccia search";
        enable_metrics = false;
      };

      search = {
        safe_search = 0;
        # dsh-free-search speaks JSON only; without this it gets HTML.
        formats = [
          "html"
          "json"
        ];
      };

      server = {
        # The module's default is 127.0.0.1; Caddy reaches the container by IP.
        bind_address = "0.0.0.0";
        port = 8888;
        secret_key = "$SEARXNG_SECRET";
        limiter = false;
        image_proxy = false;
      };

      ui = {
        default_locale = "en";
        query_in_title = true;
      };

      # Upstream disables the engines most affected by bot walls; a private
      # instance wants them, and without these it only queries Brave and DDG.
      engines = [
        {
          name = "google";
          disabled = false;
        }
        {
          name = "bing";
          disabled = false;
        }
        {
          name = "qwant";
          disabled = false;
        }
      ];
    };
  };

  sops.secrets."searxng_secret" = {
    sopsFile = ./secrets.yaml;
    key = "secret_key";
  };

  sops.templates."searxng.env" = {
    content = "SEARXNG_SECRET=${config.sops.placeholder."searxng_secret"}\n";
    # searx-init rewrites settings.yml from the environment, searx reads it.
    restartUnits = [
      "searx-init.service"
      "searx.service"
    ];
  };

  networking.firewall.allowedTCPPorts = [ 8888 ];
}
