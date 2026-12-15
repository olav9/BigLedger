# Backlog

## Track where items go

Follow every item's count across bags and bank, and record why it dropped or rose. The result: per item, "where did it go", and later what crafted items really cost.

**How:** keep a count per item ID across bags, bank and reagent storage (`C_Container`; `BAG_UPDATE_DELAYED`, `BANKFRAME_OPENED`). Moving items between bags and the bank changes nothing. When a count changes, attribute it to whatever happened in the same moment:

| Outcome | Signal |
|---|---|
| Used (potions, food, scrolls) | `UNIT_SPELLCAST_SUCCEEDED` with the item's spell (`C_Item.GetItemSpell`), count drops by one |
| Crafted with (reagents) | a recipe cast with the profession window open; the reagents' counts drop |
| Crafted (outputs) | the same craft; the product's count rises |
| Mailed | `SendMail` hook: attachments and recipient |
| Traded | `TRADE_SHOW` … `TRADE_ACCEPT_UPDATE`/trade closed: items given and received, with the other player |
| Deleted | `DeleteCursorItem` hook / `DELETE_ITEM_CONFIRM` |
| Bought from or sold to a vendor | already tracked (`Vendor.lua`) |
| Listed on the auction house | already tracked (listings) |

Anything left unexplained is recorded as "other", with the debug log showing what happened around it.

**Step 2: crafting cost.** An estimate from average purchase prices is built (`Crafting.lua`). What's left is the exact version, per craft: carry the ingredients' cost (from purchases) into the crafted item, so selling it shows real profit. Gathered ingredients have no purchase price; they count as free unless a market price is available (the user's wow-markets companion might provide prices).

**Check in game first:**
- the profession API on Forever: Auctionator runs its retail crafting code there (`C_TradeSkillUI.GetRecipeSchematic` for reagents and amounts, `GetRecipeOutputItemData` for the product, with an `IsForever` branch that only skips crafting orders), and Syndicator listens to `TRADE_SKILL_ITEM_CRAFTED_RESULT`. Still to probe: what that event carries, and whether recipes are readable with the profession window closed;
- whether casts and bag contents are readable in combat on Forever (ManaMaster reads casts, but items haven't been checked).

## Smaller items

- Crafting tab: a Market column with Auctionator's latest scanned price (optional dependency), used for the margin, clearly marked, when there are no own sales. Check its price API on Forever first.
- Test buying a non-stackable item (item buyout through `PlaceBid` + `AUCTION_HOUSE_PURCHASE_COMPLETED`); only commodity purchases are confirmed.
- Packaging and CI like ManaMaster's (BigWigs packager, `check.sh`, `validate-package.sh`), once Ledger has a CurseForge project.
