# Tev1 0.8B

API decisionale Ollama su `https://dec.puccia.org/v1/systemone`.

- LXC `tev1`, ID 141, IP `10.0.46.141`, 4 core, 8 GiB RAM, disco 24 GiB.
- Ollama 0.40.10 in Docker, avvio automatico e modello `tev1:0.8b`.
- Modelli persistenti in `/opt/tev1/data`; inferenza su CPU.
- Caddy termina TLS con il certificato wildcard esistente.
- Nessuna autenticazione applicativa: accesso secondo la rete del proxy Caddy.

## Installazione

Nell'ambiente di sviluppo del repository:

```sh
cd terraform
tofu init
tofu plan -var-file=secrets.tfvars -target=module.tev1 -out=tev1.tfplan
tofu apply tev1.tfplan
rm tev1.tfplan
cd ..
```

Il modulo esegue automaticamente il playbook. Per riapplicarlo:

```sh
ansible-playbook -i ansible/inventory.yaml ansible/tev1/tev1.ansible.yml --limit tev1
```

Validare e applicare il Caddyfile sul proxy, quindi verificare che il DNS
`dec.puccia.org` punti allo stesso ingresso degli altri servizi.

## Esempio

```sh
curl https://dec.puccia.org/v1/systemone \
  -H 'Content-Type: application/json' \
  -d '{"model":"tev1:0.8b","state":"Hello World","questions":{"greeting":{"type":"noul","instructions":"Does the text contain a greeting?"}}}'
```

Documentazione del modello: <https://ollama.com/library/tev1>.
