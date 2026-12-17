# BigLedger changelog

## v0.9.0-beta5

- The filter on the Ledger tab now has a checkbox for each event, so you can show any mix of bought, sold, listed, cancelled, expired and disenchanted.
- Filter by source too: auction house or vendor.
- The filter stays in the same place when you open an item.
- Recipe pages show the break-even price: the lowest auction price that covers the crafting cost after the auction house cut.

## v0.9.0-beta4

- Step to earlier days, weeks and months with the arrows, on every tab. In the History view they move the highlighted row.
- New type filter on the Ledger tab: bought, sold, listed, cancelled, expired or disenchanted.
- Tidier top bar. "Use scanned prices" is now called "Use estimates".
- Amounts from 10g no longer show copper, and from 1000g no longer silver. Hover a transaction for the exact amount.
- Fixed vendor sales being counted many times over after selling more than 12 items.

## v0.9.0-beta3

- Fixed sales, purchases and returned auctions being recorded more than once when collecting mail.
- Fixed one mail covering several purchases of the same item adding an extra purchase.

## v0.9.0-beta2

- The commands are now `/bl` and `/bigledger`. `/ledger` no longer works.

## v0.9.0-beta1

- First public beta. BigLedger was called Ledger before this.
- Auction house and vendor purchases and sales, with auction house cuts and lost deposits, per item or by day, week or month.
- Crafting tab: what your recipes cost to make, what the items sell for and the margin.
- Disenchanting tab: what each destroyed item cost and what its materials are worth.
- Estimated prices can come from Auctionator, if it's installed. Choose it under Options.
