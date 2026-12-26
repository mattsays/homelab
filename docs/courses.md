# Courses hub

`courses` (VMID 224, `10.0.46.224`) serves the static hub built from the
`~/Documents/Courses` repository on **https://courses.puccia.org**. Caddy
terminates TLS and forwards to nginx on port 80 inside the container; DNS
follows from `hosts/courses/routes.nix` like every other route.

The container is intentionally separate from the content. It only carries
nginx, rsync and a persistent root disk with:

```
/srv/courses/releases/<timestamp>/   one directory per published build
/srv/courses/current                 symlink to the active release
```

Caching: nginx marks `index.html` and the JSON payloads `no-cache` (the
browser keeps them but revalidates against the ETag), while the hashed files
under `assets/` and `hub-assets/` are `immutable` for a year. A plain reload
is therefore enough to see a new publish.

## Publishing changes

Notes, slides and notebooks live in `~/Documents/Courses`. After editing,
publish from that repository:

```bash
./publish.sh
```

The script builds the whole hub with CourseSiteEngine (`build-hub`), uploads
`dist/` to a new release directory over rsync/SSH, atomically swaps the
`current` symlink and keeps the latest three releases for rollback. It needs
the Mac's SSH key (`~/.ssh/puccia.key`) and the container's SSH server; nothing
is built on the container.

Environment overrides:

| Variable | Default | Purpose |
| --- | --- | --- |
| `COURSES_PUBLISH_TARGET` | `root@10.0.46.224` | SSH destination |
| `COURSESITE` | `~/Documents/CourseSiteEngine/bin/coursesite.mjs` | CourseSiteEngine CLI |
| `COURSES_PUBLISH_KEEP` | `3` | releases kept on the server |

Rollback: publish the previous build again, or point `current` at an older
release:

```bash
ssh root@10.0.46.224 'ls -1t /srv/courses/releases'
ssh root@10.0.46.224 'ln -sfn releases/<old> /srv/courses/current.next && mv -Tf /srv/courses/current.next /srv/courses/current'
```

## Container deploy

The service is declared in `topology.nix`, `hosts/courses/default.nix` and
`hosts/courses/routes.nix`. To create or update the container itself:

```bash
nix run .#deploy -- courses
```

The container is `persistent`, so a plan protects it from accidental
destruction. The `current` symlink and the `/srv/courses` files are on the
container root filesystem, which is covered by the nightly PBS snapshot; if the
container is ever recreated, `./publish.sh` restores the site.
