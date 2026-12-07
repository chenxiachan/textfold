# Deploying the share Worker

TextFold's share links live in a Cloudflare Worker (`textfold-share`) with an R2 bucket. The app sends the file its
Download makes. The Worker keeps it 14 days, and shows it inside a page of its own where only the scripts of a
TextFold release can run. Those scripts are listed in the release's `share-hashes.json`.

You run these steps yourself, in this folder (`share/worker`), signed in to the Cloudflare account that already runs
`openshelf-events`.

## Once

1. Enable R2 in the Cloudflare dashboard (R2 Object Storage). Cloudflare may ask for a payment method even on the free
   plan. The free allowance covers small sharing: 10 GB stored, and downloads are not charged.

2. Sign in, if wrangler is not signed in already:

   ```sh
   npx wrangler login
   ```

3. Create the bucket:

   ```sh
   npx wrangler r2 bucket create textfold-share
   ```

4. A rule that deletes old files. Links are refused once their 14 days are over in any case; this rule frees the space
   within a day after that:

   ```sh
   npx wrangler r2 bucket lifecycle add textfold-share links s/ --expire-days 14
   ```

   Nothing under `hashes/` expires. If your wrangler names these options differently, the dashboard does the same:
   R2, the bucket `textfold-share`, Settings, Object lifecycle rules.

5. The salt the daily counts are kept under, so that no address is ever stored. Nobody needs to know it. (The counts
   themselves are a Durable Object, one a day; `wrangler deploy` makes it, and it deletes its counts after two days.)

   ```sh
   openssl rand -hex 32 | npx wrangler secret put SALT
   ```

6. Deploy:

   ```sh
   npx wrangler deploy
   ```

## After each change to the Worker

```sh
npx wrangler deploy
```

## Where links point

The account's workers.dev subdomain is `openshelf-pub`, so links look like
`https://textfold-share.openshelf-pub.workers.dev/s/…`. Renaming that subdomain would change the address of
`openshelf-events` too.

Addresses under `*.workers.dev` are often unreachable from mainland China. A custom domain attached to the Worker
fixes this later: Workers, `textfold-share`, Settings, Domains and Routes. The app then needs the new address.

## What a link needs

A link can only be made from a TextFold version whose GitHub release has `share-hashes.json` among its files. For any
other version the Worker answers `unknown-version`, so no link is made that could not be shown. The Worker reads each
version's list once and keeps a copy in the bucket.

## A quick check after deploying

```sh
curl -sI https://textfold-share.openshelf-pub.workers.dev/s/aAAAAAAAAAAAAAAA
```

This should answer `404` with `x-robots-tag: noindex, nofollow`.

## Settings (wrangler.toml)

| Name | What it is |
| --- | --- |
| `MAX_BYTES` | the whole file as sent (gzipped by the app), 25 MiB |
| `PER_IP_DAY` | links a day from one address (an IPv6 address counts by its /64) |
| `GLOBAL_DAY` | links a day from everyone |
| `GLOBAL_BYTES_DAY` | bytes a day from everyone, 500 MiB: kept 14 days, at most 7 GiB, within R2's free 10 GB |
| `MIN_VERSION` | optional; older apps are refused, and links they made are no longer shown |
| `REPORT_URL` | a Report link in the bar (`https:` or `mailto:`), `{link}` in it the link reported; a new GitHub issue, filled in |

## When something goes wrong

No new links at all, at once (links already made still open):

```sh
npx wrangler deploy --var GLOBAL_DAY:0
```

The next plain `npx wrangler deploy` restores the setting in wrangler.toml.

One link taken down (its id is the last part of its address):

```sh
npx wrangler r2 object delete textfold-share/s/<id> --remote
```

## What it can cost

On the Workers free plan a request over 100,000 a day is refused, never charged. R2 is charged only past its free
allowance: 10 GB stored, 1 million writes and 10 million reads a month. `GLOBAL_BYTES_DAY` keeps the bucket under 7 GiB.
The app sends each page gzipped and it is kept so: a paper with its PDF is 5 to 9 MiB, 2 to 4 MiB gzipped (about 3 MiB of
every page is pdf.js and the reader), so 500 MiB a day is about 160 links. A look at a link is two requests, the page
and the file in it (the page carries its icon, so no request for /favicon.ico): about 50,000 looks a day.
Each upload writes once, and each view reads at most twice, so 100,000 requests a day stay under 10 million reads a
month. The account's notifications (Billing budget alert, and Usage based billing for R2's storage, writes and reads)
send an email well before any of these is reached.

## Tests

From the repository's root:

```sh
node --test 'share/worker/test/*.test.mjs'
```
