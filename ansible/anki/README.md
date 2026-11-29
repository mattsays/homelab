# Anki sync server per AMGI

[AMGI](https://github.com/antigluten/amgi) è un client iOS compatibile con Anki.
Questo servizio esegue il [server ufficiale Anki](https://docs.ankiweb.net/manual/sync-server)
dal pacchetto Python `anki`, versione 26.9.3.

- Container LXC: `anki`, ID 139, IP `10.0.46.139` (verificare che siano liberi prima del deploy).
- Endpoint HTTPS: `https://anki.puccia.org/`.
- Dati persistenti: `/opt/anki/data`, inclusi collezioni e media.
- Credenziali: `/opt/anki/secrets.env`, leggibile solo da root.

## Installazione

Dalla radice del repository, entrare nell'ambiente con `nix develop`.
Preparare le credenziali prima di creare il container:

```sh
cp ansible/anki/secrets.env.dummy ansible/anki/secrets.env
```

Modificare `SYNC_USER1=mattia:CHANGE_ME` con nome utente e password scelti.
`secrets.env` è escluso da Git e dal contesto di build Docker. Per password
contenenti `$`, racchiudere il valore tra apici singoli per evitare
l'interpolazione di Docker Compose. Si possono aggiungere `SYNC_USER2`, ecc.

Creare il container con il flusso Terraform/OpenTofu del repository:

```sh
cd terraform
tofu init
tofu plan -var-file=secrets.tfvars -target=module.anki -out=anki.tfplan
tofu apply anki.tfplan
rm anki.tfplan
cd ..
```

Il modulo LXC esegue automaticamente il playbook Ansible del servizio.
Le credenziali API Proxmox sono salvate in `terraform/secrets.tfvars`, escluso
da Git e con permessi `0600`. Il token `root@pam!homelab-terraform` resta attivo
per i deployment successivi.
Per aggiornare un container già creato:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/anki/anki.ansible.yml --limit anki
```

Fare puntare il DNS `anki.puccia.org` a Caddy, come gli altri sottodomini,
quindi applicare la configurazione del proxy:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/caddy/update.ansible.yml --limit caddy
```

In AMGI impostare il server personalizzato `https://anki.puccia.org/` e le
credenziali definite in `SYNC_USER1`. Il servizio espone API di sincronizzazione,
non un'interfaccia web. Verificare caricamento e scaricamento di un mazzo con media.

## Aggiornamenti e backup

Aggiornare `ANKI_VERSION` nel Dockerfile e rieseguire il playbook. Mantenere la
versione del server compatibile con i client. Eseguire un backup di
`/opt/anki/data` a servizio fermo prima degli aggiornamenti; conservare anche
`secrets.env` in modo sicuro. Il limite di upload predefinito di Anki è 100 MB;
si può personalizzare con `MAX_SYNC_PAYLOAD_MEGS` in `secrets.env`.
