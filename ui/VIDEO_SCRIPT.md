# Strikewheel demo video script (target ≈ 4:55, limit 5:00)

This is a click-by-click script. **Do** is what you click and **Say** is a suggested voiceover; put it in your own
words. **Look** is what you point the viewer to (hover the cursor over it while you talk).

The script runs on **Story mode**: each **Next ▸** sends that step's real transactions to the local chain. The bottom bar
shows a caption for each step, so viewers can follow even if they skip the audio.

---

**Running long?** Trim Scene 7 to its first sentence and skip the optional curator refusal. That saves about
20 s.

## Before recording (off camera)

1. Start everything with `./ui/demo.sh`. Wait until the page opens at `http://localhost:5173`.
2. Open **`http://localhost:5173/?story`** (Story mode opens on load).
3. Set up the browser:
   - Use a full-screen window at **1920×1080** and 100% zoom.
   - Hide the bookmarks bar, close DevTools, and silence notifications.
4. Click **↺ Restart** in the story bar. The chart should show a single green band (the PUT) and the vault at **$0**.
5. Do one full dry run of this script, then click **↺ Restart** again. Reset takes about a second, so retakes are cheap.
6. Optional: have a title slide or the README open in another tab for the intro and outro.

If a step's transaction fails, the bar stays on that step and a red message appears at the bottom. Click
**↺ Restart** and start the take again. If Restart itself fails, re-run `./ui/demo.sh`.

---

## Scene 1: Intro (0:00 – 0:25)

**Do:** Story bar on step **1/9 "The idea"**. Don't click anything yet.

**Say:**
> "This is Strikewheel, a Uniswap v4 hook that runs the options wheel for a pool of depositors. It sells
> cash-secured puts and covered calls with concentrated liquidity, and the hook itself turns the wheel. No keeper,
> no off-chain bot."

**Look:** the page title, then the ETH/USDC price at the top (≈ 2,999).

---

## Scene 2: The idea (0:25 – 0:50)

**Do:** stay on step 1. Hover over the **green band** on the chart.

**Say:**
> "The key observation: single-sided liquidity just below the price behaves like a sold put. If ETH falls through it,
> your USDC gets converted into ETH at those prices, exactly like being assigned. Liquidity above the price is a
> covered call. Traders crossing the range pay swap fees, and those fees are the option premium."

**Look:** the band's edges (≈ 2,505 and 2,824 on the right axis), then the legend "PUT holds USDC below the price".

---

## Scene 3: Deposit, selling a PUT (0:50 – 1:10)

**Do:** click **Next: Deposit → sell a PUT ▸**.

**Look:**
- **Vault** panel: about **$100,000**, all USDC (green bar), badge **CASH-SECURED PUT**.
- **On-chain events**: "Deposited 100,000 USDC → vault sells a cash-secured PUT".

**Say:**
> "A depositor adds 100k USDC. The hook is the only LP in this pool and places all of it below the price as a PUT.
> Shares are proportional to liquidity, so no price oracle is used to mint them."

---

## Scene 4: Volatility raises the premium (1:10 – 1:55)

**Do:** click **Next: Volatility raises the premium ▸**. Four swaps run back and forth, each in its own block.

**Look:**
- The price line zig-zags **above** the band.
- The **Option premium** gauge goes from **0.30%** to about **1.9%** and turns amber.
- The events list shows "Volatility … ticks → swap fee …%" climbing.
- **Vault → Premium earned stays at $0.**

**Say:**
> "Real option premiums rise with volatility, so this pool's fee does too. The hook measures how far the price
> moved once per block, before the block's first swap, so a trade can never raise the fee it pays itself. The fee
> is capped at 3%."
>
> "Notice these trades happen above our range. The vault isn't paid for them, and neither is anyone else: there's
> no liquidity there, which is why 'Premium earned' is still zero. They only raise the rate, and the next trader
> who actually reaches our range pays it."

**If someone asks how the fee is computed** (keep this off the video unless you have time):
`fee = 0.30% + volatility × 0.001%`, capped at 3%. Volatility is the sum of each block's price move in ticks
(1 tick ≈ 0.01%, at most 500 per block), halving every hour of calm. The four choppy swaps pay 0.30%, 0.70%,
1.10% and 1.50%: each one pays for the *previous* block's move, never its own.

---

## Scene 5: A curator tunes the next option (1:55 – 2:20)

**Do:** click **Next: A curator tunes the next option ▸**. Without Story mode: **Tighter** in the **Curator** card.

**Look:**
- **Curator** card: "Queued · applies at the next flip or roll: 3% from the price, 6% wide".
- The green band on the chart **does not move**. Instead the **NOW** zone splits: a dashed amber **NEXT** outline
  appears beside it, "CALL if assigned · curator's settings · 2,581–2,741": exactly where the next option goes
  when the PUT is crossed. Point at it.
- **Events**: "Curator queued: 3% from the price, 6% wide · applies at the next flip or roll".

**Say:**
> "Strikewheel also has a curator: a separate key that tunes how far out of the money and how wide the options
> are. It can only choose within limits the owner sets, and it has no function that touches funds. Its choice never
> moves the live option. It's queued for the next flip or roll, and the dashed outline shows where that next call
> will go."

**Optional (+5 s):** click **Try outside the limits** in the Curator card. A red message appears: "Refused by the
hook: outside the owner's limits (OutOfBounds)". Say: *"And if it asks for more than the owner allows, the hook
refuses."*

---

## Scene 6: Price falls through the PUT, the flip (2:20 – 3:00)

**Do:** click **Next: Price falls through the PUT ▸**.

**Look:**
- The price line drops through the green band.
- A **⇅ marker** appears and the band turns **amber** above the price: the CALL. It's **narrower and closer**
  (2,581–2,741) than the old PUT: the curator's settings took effect at this flip, and the Curator card's "Now"
  switches to 3% / 6%. The CALL lands exactly on the NEXT outline from the previous scene, which disappears.
- **Vault**: now holds **ETH** (amber bar), badge **COVERED CALL**.
- **Events**: "PUT assigned across 2,505–2,824: vault bought ETH and now sells a covered CALL · +$1,899 premium",
  and "Curator's settings now active".
- **Vault → Premium earned** jumps from $0 to about **$1,900**: 1.9% of the ~$100k the seller traded with the vault.

**Say:**
> "ETH crashes through the put. The seller took our USDC across the whole range, so we were assigned ETH.
> *This* is where the vault gets paid: the seller paid 1.9% on everything they traded with us, about nineteen
> hundred dollars, instead of 0.3% in a calm market. That's the premium."
>
> "And inside that very swap, in afterSwap, the hook flips the vault into a covered call. This is why it has to be
> a hook. A keeper could be late, and the position would convert back before anyone re-placed it. Notice the new
> call is narrower: that's the curator's setting, applied at this flip."

---

## Scene 7: Why the CALL sits where it does (3:00 – 3:20)

**Do:** click **Next: Assigned: now a covered CALL ▸**. This step only narrates; no transaction runs.

**Look:** the amber band sits **above the old PUT's lower edge**, far above the crash price.

**Say:**
> "Notice the call isn't placed at the crash price. Since the hook is the only LP, anyone can push the price
> around for free outside the range. If we re-placed at spot, an attacker could crash the price, let us sell
> ETH cheap, and buy it back. So flips are anchored to the strike, and the tests run that exact attack and show it
> loses money."

---

## Scene 8: Price rises through the CALL, one full turn (3:20 – 3:55)

**Do:** click **Next: Price rises through the CALL ▸**.

**Look:**
- The price line rallies through the amber band, a second **⇅** appears, and the band turns **green** again.
- **Vault**: back to all USDC, and the value is now **above $100k** (about $104,400 in my runs). **Premium earned**
  rises to about **$4,400**.
- **Events**: "CALL called away across 2,581–2,741: vault sold its ETH and is back to selling a PUT · +$2,506 premium".

**Say:**
> "ETH rallies through the call. The vault sells the ETH it was assigned, higher than it bought it, and the buyer
> pays the premium again. Then it flips back to a put. One full turn of the wheel. The depositor earns twice: the
> spread from buying low through the put and selling high through the call, plus the swap fees every time the
> price crosses the range."

---

## Scene 9: Untouched epochs roll (3:55 – 4:15)

**Do:** click **Next: Untouched epochs roll ▸**. The clock jumps 7 days, then `roll()` is called.

**Look:**
- A **↻ marker** appears and the green band moves **up toward the price**.
- **Events**: "Epoch expired untouched → PUT rolled toward the price".
- **Vault** panel: the epoch countdown restarts at about 7 days.

**Say:**
> "If an option expires untouched, anyone can call the permissionless roll, or the next swap does it automatically.
> The range moves toward the price, but at most one bounded step per epoch, so the price can't be walked around
> in a single block."

---

## Scene 10: Withdraw (4:15 – 4:30)

**Do:** click **Next: Withdraw ▸**.

**Look:** **Events**: "Withdrew … USDC + … ETH". The vault goes to $0.

**Say:**
> "Depositors can leave at any time, even mid-conversion, and get their pro-rata share of both tokens and the
> premium earned."

---

## Scene 11: Outro (4:30 – 4:50)

**Do:** close the story bar (**✕**) so the whole chart shows the full cycle. Optionally switch to the README tab.

**Say:**
> "Everything you saw was real transactions against the real hook on a local chain. The repo has 85 Foundry tests,
> including fuzzing and the manipulation attack, plus deploy scripts for Unichain Sepolia. That's Strikewheel: the
> options wheel, run by a Uniswap v4 hook."

---

## Optional extras (if you have spare seconds)

- **Can't deposit mid-conversion** (≈ 10 s): with the story bar closed and the vault in PUT mode, click **−3%** a few
  times until the price is **inside** the green band. Then hover the disabled **Deposit 100k USDC** button. The
  tooltip says "Deposits open only while the range is untouched". Say: "Deposits pause while the position is
  mid-conversion, so nobody can buy in at a stale split."
- **The admin can't touch funds** (voiceover only): "The owner and the curator can only tune bounded parameters.
  There's no function that moves depositor funds."

## Manual fallback (without Story mode)

Close the story bar and use the buttons under the chart, in this order:

1. **Deposit 100k USDC**
2. **Choppy market**
3. **Tighter** (Curator card)
4. **Crash through PUT**
5. *(narrate the CALL placement)*
6. **Rally through CALL**
7. **+7 days**, then **Roll**
8. **Withdraw all**

**↺ Reset** in the header restarts from the freshly deployed state.
