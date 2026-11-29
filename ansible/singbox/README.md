# sing-box

Container Debian LXC non privilegiato: VMID 137, IP `10.0.46.137`,
1 core, 512 MiB RAM, disco 4 GiB. Verificare che il VMID sia libero sul nodo.
Il modulo LXC esegue automaticamente il playbook di installazione.

Il playbook Proxmox abilita persistentemente `net.ipv4.ip_forward=1`
e verifica il valore attivo, come per Reality. Non aggiunge DNAT:
la porta TCP 443 rimane assegnata a Reality. Eventuali porte sing-box
andranno definite insieme alla configurazione del servizio e al forwarding
del router.

Dal repository, usando gli strumenti di `nix develop`:

```sh
cd terraform
tofu init
tofu plan -target=module.singbox -out=/tmp/singbox.tfplan
tofu apply /tmp/singbox.tfplan
```

Il target include la dipendenza `terraform_data.singbox_forwarding`.
Il piano mirato evita di applicare modifiche estranee al nuovo container.

Installazione dal repository ufficiale:
https://sing-box.sagernet.org/installation/package-manager/#repository-installation

Il playbook installa il pacchetto stabile senza avviare automaticamente
il servizio. Dopo aver configurato `/etc/sing-box/config.json` nel container:

```sh
sing-box check -c /etc/sing-box/config.json
systemctl enable --now sing-box
```

Per ripetere installazione e verifica del forwarding dalla directory `ansible`:

```sh
ansible-playbook -i inventory.yaml --limit singbox singbox/singbox.ansible.yml
ansible-playbook -u root --key-file ~/.ssh/puccia.key -i 10.0.46.1, proxmox/singbox-forwarding.ansible.yml
```

## Hysteria 2 e certificato automatico

Dal Mac, nella directory `ansible`, eseguire senza `--limit` (il playbook
coordina Caddy e sing-box):

```sh
ansible-playbook -i inventory.yaml singbox/hysteria2.ansible.yml
ansible-playbook -u root --key-file ~/.ssh/puccia.key -i 10.0.46.1, proxmox/singbox-hysteria2-forwarding.ansible.yml
```

Il router deve inoltrare UDP 443 a `192.168.1.87`; Proxmox la inoltra
al container `10.0.46.138`. Una regola DNAT UDP 443 già rivolta a un altro
container blocca il playbook e deve essere valutata prima di procedere.
Il record `ddns.puccia.org` deve risolvere all'IP pubblico di casa
(DNS only in Cloudflare). TCP 443/Reality resta indipendente.

Certbot su Caddy usa le credenziali Cloudflare già presenti per emettere
un certificato dedicato `ddns.puccia.org`. Il wildcard non viene copiato.
Il deploy hook invia la coppia tramite SSH con host key fissata e una
chiave dedicata limitata al receiver, utilizzabile solo da Caddy.
Il receiver verifica hostname, scadenza e corrispondenza della chiave,
aggiorna atomicamente il collegamento ai file e verifica/riavvia sing-box;
in caso di errore ripristina la coppia precedente. Un timer ritenta la
consegna ogni 12 ore; `certbot.timer` gestisce il rinnovo.
I fallimenti sono consultabili con `journalctl -u singbox-certificate.service`
e `journalctl -u certbot.service` sul container Caddy.

La configurazione di sing-box è gestita da Ansible: le modifiche manuali
al suo config.json vengono sostituite al prossimo lancio. La password
viene generata una sola volta e conservata nel container.

Recuperare privatamente il link da importare nel client:

```sh
ssh -i ~/.ssh/puccia.key root@10.0.46.138 'cat /root/hysteria2-client.txt'
```

Non condividere il link: contiene la password. Provare da rete mobile,
con verifica TLS abilitata. Il server consente agli utenti autenticati
l'accesso alle destinazioni raggiungibili dal container, inclusa la LAN.
Il gateway trasparente per i dispositivi di casa richiede ancora la scelta
dell'uscita e la configurazione di routing/DNS/TUN; questo playbook configura
solo il server Hysteria 2 con uscita diretta.
