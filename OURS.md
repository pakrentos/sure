# What this fork changes

A personal fork of [we-promise/sure](https://github.com/we-promise/sure). The branch `ours` is a stable upstream release plus the
changes below; `main` mirrors upstream and is never committed to. No change here touches the database schema, so the upstream
image of the same release can run on the same data.

- **DeFi positions** (`Onchain::DefiAdapter`, `OnchainWalletAccount::DefiProcessor`): one account per 0x address, a holding per
  protocol, new protocols appear by themselves. Read from the API behind the Rabby wallet (`Provider::Rabby`): keyless, unofficial,
  limits requests per IP address, so a day of heavy testing gets refused; a refusal keeps the last known value.
- **Wallets behind Blockscout's bot challenge**: an API key (Settings > Self hosting, or `BLOCKSCOUT_API_KEY`) reads
  `api.blockscout.com`. Base and Polygon need its paid plan, so they are read from Rabby, without transfer history.
- **`POST /api/v1/transfers`**: links two transactions as a confirmed transfer. The browser extension that imports the banks calls it.

- **What crypto transfers were for** (`OnchainMovement`, `/onchain_movements`): a wallet's transfer can be income or spending with a
  category, one's own money moving, or a swap, by hand, by address, or recognised. The choice lives in the trade's `extra`.
  Coins given to a person for money (`OnchainMovement::Payments`) are linked to the bank payment, which stops being income, or to cash
  written down with the choice. A payment close in amount and date is pointed at, never linked by itself.
- **Binance P2P** (`BinanceAccount::P2pMatcher`): the fiat side is never spending and is linked to the bank payment, small change allowed.
  Deposits and withdrawals are read so that a wallet's transfer to Binance is known to be one's own.

- **Refunds and shared purchases** (`Payback`): a purchase is split into one's own part and what came back or is owed, which is excluded
  from reports, as is the money that came back. Kept in `extra`, rebuilt on every change. Set in a transaction's dialog, or by dragging
  the money onto the purchase in the list (`payback_drag_controller.js`).
- **Debts with people** (`Debt`, `/debts`): a person is a tag "Долг: name", their debt is the excluded transactions under it. Crypto
  transfers can be a debt too.
- **Totals above the transactions list** leave out excluded entries, as the reports do.

- **By person** (`Family::Breakdown`, a dashboard widget): net worth, income and spending together and for each account owner. Hidden
  while one person owns every account.

## Building

`Dockerfile.ours` puts this branch on top of the upstream image, so it builds in minutes on the server itself:

    docker build -f Dockerfile.ours --build-arg UPSTREAM=2026.12.9 \
      --build-arg COMMIT=$(git rev-parse HEAD) -t sure-ours:$(cat OURS_VERSION) .

## Taking a new upstream release

1. `git fetch upstream --tags && git merge vX.Y.Z` on `ours`.
2. Set `OURS_VERSION` to `X.Y.Z.1` (the last number counts our builds of that release).
3. Run the tests of the files above and a build against a copy of the data, then push.
