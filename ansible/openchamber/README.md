# OpenChamber come host sempre acceso

[OpenChamber](https://openchamber.dev) è un ambiente di sviluppo agentico che gira
sopra [OpenCode](https://opencode.ai). Questo servizio lo esegue come istanza
headless su un container sempre acceso, così Mac e telefono si collegano come
client e le sessioni restano vive anche a computer spento.

- Container LXC: `openchamber`, ID 140, IP `10.0.46.140`.
- Endpoint HTTPS: `https://code.puccia.org/`.
- Dati persistenti: `/opt/openchamber` (`data`, `chats`, `opencode`, `projects`).
- Segreti: `/opt/openchamber/secrets.env`, leggibile solo da root.
- Servizio: unit systemd `openchamber` (il CLI `@openchamber/web` su Node.js 24).

## Installazione

Dalla radice del repository, entrare nell'ambiente con `nix develop`.
Preparare i segreti prima di creare il container:

```sh
cp ansible/openchamber/secrets.env.dummy ansible/openchamber/secrets.env
```

Impostare una password per la UI in `OPENCHAMBER_UI_PASSWORD` e un
`OPENCODE_JWT_SECRET` casuale (`openssl rand -hex 32`). `secrets.env` è escluso
da Git.

Creare il container con il flusso Terraform/OpenTofu del repository:

```sh
cd terraform
tofu init
tofu plan -var-file=secrets.tfvars -target=module.openchamber -out=openchamber.tfplan
tofu apply openchamber.tfplan
rm openchamber.tfplan
cd ..
```

Il modulo LXC esegue automaticamente il playbook Ansible del servizio, che
installa Node.js 24 (NodeSource), il CLI OpenChamber e il server OpenCode V2, e
avvia l'unit systemd `openchamber`. Per aggiornare un container già creato:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/openchamber/openchamber.ansible.yml --limit openchamber
```

Il playbook installa gli aggiornamenti solo alla prima esecuzione (l'installazione
del CLI è protetta dal symlink `/usr/local/bin/openchamber`): per aggiornare
OpenChamber usare `openchamber update` dentro il container, per OpenCode
rieseguire lo script di installazione.

## Accesso

Fare puntare il DNS `code.puccia.org` a Caddy, come gli altri sottodomini, quindi
applicare la configurazione del proxy:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/caddy/update.ansible.yml --limit caddy
```

Aprire `https://code.puccia.org/` e accedere con `OPENCHAMBER_UI_PASSWORD`. La UI
è una PWA installabile dal browser. Il blocco Caddy usa `flush_interval -1` e
timeout lunghi perché OpenChamber ha bisogno di WebSocket e SSE non bufferizzati;
non aggiungere `encode` al sito, perché OpenChamber comprime già le risposte.

Clonare i progetti da seguire sotto `/opt/openchamber/projects`: questo container
è la fonte di verità per le sessioni che vuoi raggiungere da fuori casa. Per
collegare un'altra app OpenChamber (desktop o mobile) generare dal container un
link di pairing, con le stesse variabili del servizio:

```sh
export OPENCHAMBER_DATA_DIR=/opt/openchamber/data \
  OPENCHAMBER_CHATS_DIR=/opt/openchamber/chats \
  OPENCODE_DATA_DIR=/opt/openchamber/opencode
openchamber connect-url --port 3000 --server https://code.puccia.org --qr
```

Il link (`openchamber://connect?...`) è monouso e scade in pochi minuti.

## Aggiornamenti e backup

Aggiornare OpenChamber con `openchamber update` e OpenCode rieseguendo lo script
`https://opencode.ai/v2/install`. Eseguire un backup di `/opt/openchamber` prima
degli aggiornamenti (contiene sessioni, chat e i progetti clonati) e conservare
`secrets.env` in modo sicuro. I token dei provider e l'autenticazione Git si
configurano dalla UI e vivono dentro `/opt/openchamber/data`.
