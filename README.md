# Zigilant

Draws the murderers for the camp murder game, fairly and in secret.

1. The game master logs in at `/admin`, creates a game and gets a six-digit room code.
   The join page with the code and a QR code can be shown to everyone, e.g. on a projector.
2. Players open the site on their phone (or scan the QR code), enter the code and their name.
3. The game master draws the murderers (or picks them by hand) once everyone is in.
4. Every player can look at their role once, for 30 seconds, on the device they joined with.
   After that it is gone, so nobody can prove they are innocent.

The game master sees who the murderers are and hands out the coin. When a murderer is caught,
"New round" keeps everyone in the game, opens it for latecomers and allows a new draw.

Games are deleted, with all names, 12 days after anyone last used them.

People without a phone are added by the game master and get a printed card with a personal
code. After the draw they enter it on any phone ("No phone of your own?") to see their role
once; nothing is stored on that phone.

The main admin logs in with `ZIGILANT_PASSWORD`, sees all games and can add more game masters,
each with a generated password. They see only the games they created and the ones the main admin
gave them access to, and they can't manage game masters. Removing one logs them out at once.

## Running it

```sh
cp .env.example .env    # then set the password in .env
docker compose up -d
```

The server speaks plain HTTP on port 8080; put it behind a reverse proxy (Caddy, nginx,
Traefik) for HTTPS. Wrong passwords and codes are limited to five per minute per client
address, taken from `X-Forwarded-For`. That header must come from the proxy, so the port
must not be reachable from outside; the compose file only opens it on `127.0.0.1`.

Settings (environment variables, e.g. in `.env`):

| Variable            | Default           | Meaning                                   |
| ------------------- | ----------------- | ----------------------------------------- |
| `ZIGILANT_PASSWORD` | required          | the main admin password                   |
| `ZIGILANT_PORT`     | `8080`            | port to listen on                         |
| `ZIGILANT_DATA`     | `data/games.json` | where games are saved (`/data` in Docker) |
| `ZIGILANT_WEB`      | `web`             | folder with the web pages                 |

Games are saved after every change, so a restart loses nothing.

## Development

Needs Zig 0.18 (see `minimum_zig_version` in [build.zig.zon](build.zig.zon)).

```sh
ZIGILANT_PASSWORD=test zig build run    # http://localhost:8080
zig build test
```

## License

[PolyForm Noncommercial 1.0.0](LICENSE)
