# Meeting point

Joins two computers that cannot reach each other directly, for "Connect from anywhere" in Novrin Remote. It is a small
Cloudflare Worker with one Durable Object for each room. What it passes on is encrypted between the two computers: it
sees neither pictures nor keys nor codes. It does see the internet addresses of both, when they connect and how much
they send. It stores and logs nothing.

## Run your own

You need a free Cloudflare account and Node.js 22 or newer.

```
npm install
npx wrangler login
npx wrangler deploy
npx wrangler secret put KEY
```

`deploy` prints the address, `https://novrin-meet.<your name>.workers.dev`. `KEY` is a password of your own choice: with
it only computers that know it may wait there, so strangers cannot use your meeting point. In Novrin Remote type
`novrin-meet.<your name>.workers.dev#<your key>` on every computer that is to be seen. The others need only the part before `#`.

Set a key. Without one anybody who learns the address can use up your daily limit. Even with one, a stranger who knows
the address can waste requests, but cannot see or reach anything.

## Limits of the free plan (looked up in December 2026)

100,000 requests a day, and 20 messages that come in count as one request. A computer that only waits costs almost
nothing. When the limit is reached, nobody can connect from anywhere until midnight UTC; at home and over a VPN
everything goes on. The rules of the calls are in `../docs/design.md`, "From anywhere".

## Try it here

```
node local.js        starts it on this computer only and prints its address
npm test
```
