# BigLedger changelog

## v1.0.0-beta3

- Fixed sales at a second vendor recording everything you had sold to the vendor before, several times over. A sale is now only recorded once the item has left your bags.

## v1.0.0-beta2

- Character menu: pick any mix of your characters, with class colours and race icons. "All characters" ticks them all, or goes back to just this one.
- Repairs are tracked, as Repaired events on the Ledger tab.
- Vendor sales count in the crafting numbers: average sale, margin, net sales and gross profit.
- Crafting tab: filter by profession.
- Disenchanting: the item page shows what went in and what came out side by side, and lists every time you disenchanted that item.
- Trade details and disenchanting item pages no longer have a totals row at the bottom.
- Fixed vendor sales going missing when the buyback list is full of identical stacks.

## v1.0.0-beta1

- Trades with other players are tracked: items, gold and enchants, each way.
- New Trades tab: every trade with what you gave and received, its estimated net value and who you traded with. Click a trade for its details: each side with item values, what it did in your ledger, and all your trades with that player.
- On the Ledger tab, traded items, enchants and gold show as Traded events. Items you trade for gold or other items get a price from what came back, valued from your own sales and purchases first, then your price source, then vendor prices. So materials bought from players count in your crafting costs.
- Traded enchants get one row each, with an enchanting icon. The category menu has Enchants and Gold.
- The History view is now called Events, and the category button says "All item categories" when nothing is chosen.
- Losses are shown in red, the whole amount.
- Crafting yields use the crafts of the period shown, then all crafts, then the recipe. "Last 30 days" and Use estimates always use the last 30 days.
- Auction house updates no longer switch the window to All.
- All characters now sits at the left of the second row on every screen.
- Amounts from 1g no longer show copper.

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
