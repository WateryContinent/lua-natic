# Mobile controls

Lua-natic 0.1.37 adapts the supplied mobile game's touch behaviour for the modded desktop game. Rebuild with the installer to include it.

| Interaction | Behaviour |
| --- | --- |
| Tap a hand card | Select or deselect it normally |
| Hold a hand card | Inspect without selecting it on release |
| Tap a Joker, consumable or pack | Keep its description open; tap elsewhere to dismiss |
| Drag a shop card | Drop on Buy, or Buy & Use for a usable consumable |
| Drag a voucher or booster | Drop on Redeem or Open |
| Drag a card from an open pack | Drop on Select, or Use for applicable consumables |
| Drag an owned Joker or consumable | Drop on Sell; consumables also have Use |
| Drag outside an action zone | Do not perform a transaction |
| Add a second finger | Keep the original finger in control; do not hand over the drag |
| Leave the app or resize it | Cancel the gesture rather than finishing a purchase or sale |

The larger action buttons remain available as a touch-friendly alternative. Game and mod callbacks still decide affordability, inventory space, valid consumable targets, pack choices and selling rules. Optional short vibration respects the rumble setting and runtime support.

## Source audit

Compared mobile input dispatch in `main.lua`, touch timing and focus in `engine/controller.lua`, `CardArea` dragging/highlighting, `Card` tap/hold helpers, Node/Moveable/UIElement behaviour, action-zone definitions, transaction callbacks and vibration dispatch.

The key missing piece for packs was the mobile exception that makes consumable-style card areas draggable. Other gaps were the desktop hover timer, missing hold-versus-tap distinction, changing touch ownership, stale release positions, and cancellation when input was interrupted.

The adapter observes native touch events before the game's event loop filters them, suppresses their duplicate mouse events, and feeds the existing controller. A press and release received in the same frame are processed in order. Gesture distance tracks the furthest movement, so dragging away and back does not become a tap.

## Deliberate boundaries

- No proprietary mobile game files are distributed with Lua-natic.
- Mouse, keyboard, controller navigation and transaction logic remain with the existing game/mod implementations.
- Card highlighting and action buttons remain available rather than adopting the mobile version's hand-only highlighting restriction.
- The supplied `swipe_up` and `swipe_down` helpers had no Lua call sites in the audited source. They are not enabled as unrestricted purchase/sell shortcuts; explicit drop zones are used instead.
- Store services, cloud saves, splash videos and platform-specific haptic styles are not control ports. General menu auto-resizing remains removed.

This is a source audit and implementation, not confirmation from a device run. Device checks are still needed for rapid taps, every pack type, modded consumables, multi-touch, interrupted gestures and controller switching.
