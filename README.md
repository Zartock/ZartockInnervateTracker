# Zartock Innervate Tracker

Shows the druids in your group and whether their Innervate is ready.

I wanted to know when the druids in my group could Innervate again without
asking in chat every few minutes. With this addon, each druid in your party
or raid gets a small bar. It says "Ready" when Innervate is up and counts
down when it's on cooldown. For the 20 seconds after a cast, the bar turns
blue and shows who got the Innervate, for example "Leafy > Holypriest".

## Commands

| Command      | What it does                                                         |
| ------------ | -------------------------------------------------------------------- |
| `/zit unlock` | Shows the list with sample druids so you can drag it into place. |
| `/zit lock`  | Hides the sample druids and locks the list again. While locked, clicks go straight through it, so it never gets in the way of turning the camera. |
| `/zit`       | Switches between unlocked and locked.                                 |
| `/zit reset` | Puts the list back in its default position.                          |
| `/zit debug` | Prints a line in chat whenever the addon notices an Innervate. Handy if a cooldown doesn't show up. |
| `/zit probe` | Prints what the game lets the addon see about Innervate right now. Use it while someone has the buff. |

## Good to know

The addon also notices Innervate when the buff lands on someone in your group, so you'll see the cooldown even if the druid doesn't run the addon.

The game only tells addons about casts by group members who are near you. If a druid casts Innervate far away, or used it before
joining your group, the addon can only find out if that druid also runs it.
Every copy tells the group about its own druid's cooldown. Druids it hasn't
heard about are shown as ready.

Druids under level 40 aren't listed, because they haven't learned
Innervate yet. Cooldowns are saved, so a /reload or relog doesn't reset
them.

## Feedback

Found a bug or have a suggestion? Please open an issue on the project's
GitHub page.
