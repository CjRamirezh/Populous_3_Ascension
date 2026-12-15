# Sound and music

## How the rhythm changes

At the start of a level, one of ten drum banks is selected at random.
Each bank contains short passages. The [music director](../audio/MusicDirector.gd)
selects a new passage when the previous one finishes, using the current
level of musical intensity. A change in intensity can therefore take a few
seconds to become audible.

Most passages last 3.84 seconds. In drum bank 2 they last 7.68 seconds.
A sustained background sound plays beneath the drums. The title screen
has its own background track, while levels draw from four others.

## Sound effects

The original game assigns each sound event a number. A table of 229
entries supplies the samples, volume and playback rate. Some events have
several possible samples, so the same action can sound slightly different
each time.

The [event list](../audio/SoundEvents.gd) identifies the sounds used by
the game. The [audio bank](../audio/AudioBank.gd) selects a sample and the
[effects player](../audio/SfxPlayer.gd) plays it. Additional recordings for
Sacrifice are listed in the [sound credits](../ascension/sounds/sacrifice/README.md).
