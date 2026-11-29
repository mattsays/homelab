# SearXNG

Meta-motore di ricerca privato, esposto su `https://search.puccia.org`.
`dsh-free-search` lo usa come motore keyless al posto delle API a quota
esaurita; qualunque altro servizio dell'homelab può interrogarlo via JSON.

- LXC `searxng`, ID 142, IP `10.0.46.142`, 2 core, 2 GiB RAM, disco 8 GiB.
- Immagine `searxng/searxng:2026.11.13-219b63b20`, `restart: unless-stopped`,
  container con `onboot` attivo (sopravvive al riavvio del nodo).
- Configurazione in `/opt/searxng/config/settings.yml`; secret in
  `/opt/searxng/secrets.env` (`SEARXNG_SECRET`).
- API JSON: `http://10.0.46.142:8888/search?q=...&format=json` (LAN) e
  `https://search.puccia.org/search?q=...&format=json` (pubblico, TLS wildcard).

## Engine attivi

Google, Bing e Qwant arrivano **disabilitati** dal `settings.yml` upstream;
qui sono riattivati, insieme ai default Brave e DuckDuckGo. Google è quello
che più facilmente risponde con un CAPTCHA: se i risultati si diradano,
guarda `/preferences` per capire quale engine è stato sospeso.

Le lingue dell'interfaccia usano codici **corti** (`it`, non `it-IT`): un
codice non valido in `ui.default_locale` fa fallire l'avvio del worker con
`ValidationException` e l'API risponde 500. Se le query italiane tornano
troppo in inglese o in cinese, imposta `search.default_lang: "it"` e
riapplica il playbook.

## Installazione

Nell'ambiente di sviluppo del repository:

```sh
cd terraform
tofu init
tofu plan -var-file=secrets.tfvars -target=module.searxng -out=searxng.tfplan
tofu apply searxng.tfplan
rm searxng.tfplan
cd ..
```

Il modulo crea il container e lancia da solo il playbook (`local-exec`).
Per riapplicare la sola configurazione:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/searxng/searxng.ansible.yml --limit searxng
```

Il playbook copia `settings.yml`, riavvia il container quando il file cambia e
verifica l'API **dal controller** sulla porta pubblicata (lo stesso path che
usa `dsh-free-search`), non via SSH: un `sshd` sotto carico non deve far
fallire un deploy già riuscito.

## Verifica

```sh
curl -s 'http://10.0.46.142:8888/search?q=deepseek+harness&format=json' | jq '.results | length'
curl -s 'https://search.puccia.org/search?q=deepseek+harness&format=json' | jq -r '.results[:3][] | .url'
```

## Integrazione con DeepSeek Harness

Impostazioni → `dsh-free-search` → **SearXNG instances**:

- `http://10.0.46.142:8888` — dalla LAN, percorso più corto (nessun TLS, nessun
  hop in più);
- `https://search.puccia.org` — se ti serve anche da fuori casa.

Poi verifica con `free_search_test` su `searxng`. `ddg` e `bing` restano
attivi come fallback: se l'istanza degrada, DSH continua a cercare.

## Esposizione pubblica

Il vhost è attivo nella Caddyfile del proxy (`ansible/caddy/Caddyfile`) e si
applica con:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/caddy/update.ansible.yml --limit caddy
```

Attenzione: senza autenticazione, chiunque conosca l'URL può usare l'istanza
come proxy verso Google e Bing, e gli abusi finiscono sull'IP di casa. Se
iniziano i blocchi, le strade sono Tailscale oppure un header `Authorization`
verificato da Caddy, con `searxngBearerToken` lato DSH.

## Aggiornamento

Cambia il tag dell'immagine in `compose.yml`, poi rilancia il playbook.
