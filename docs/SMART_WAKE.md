# Smart wake alarm for the Amazfit Helio Strap (this fork only)

You set a time and, if you want, up to 15 or 30 minutes before it. At that time the strap vibrates by itself, and two
minutes later the iPhone goes off. Before it, the strap may vibrate earlier if your heart rate jumps. Everything happens on the
iPhone and the strap: no server, no account, no subscription. The Zepp app can stay open.

This file is the plan of record: what the alarm promises, the rule it follows, what the studies support and what they don't, and
what still has to be tried on a real strap. Numbers shown in the app come from here.

## 1. Two promises, kept apart

1. **At the set time something always goes off.** The alarm is stored on the strap itself and on the iPhone when you save it. Both
   work with OpenCircuit closed, and nothing that happens during the night can take either away.
2. **A little earlier, only with a reason.** This part needs the app running all night near the strap, so it can fail. Then the
   first promise does its job, and in the morning the app says what happened.

The app says what it did and saw, never what that did to you: "Vibrated at 6:47", never "woke you". A vibration counts only when the
strap answered it, an alarm counts as saved only when the strap's own list shows it.

## 2. The rule

One heart-rate reading a second comes in. For each one (`WakeMomentDetector.Parameters`):

| Step | Value |
|---|---|
| Now | the mean of the last 10 s |
| Usual | the median of the 5 min that ended 30 s ago |
| Jump | now minus usual |
| What counts | 6 times the sleeper's own wobble (1.4826 × median of the last 90 minutes' jumps, sign ignored), never less than 8 bpm nor more than 12 |

The first jump that counts, inside the window, makes the strap vibrate at once: 6 s on, 1 s off, eight times. Not earlier than 20 minutes
after the alarm was made or its window made longer, not later than 90 s before the set time, once a morning.

It doesn't know sleep stages and doesn't try to: the strap's stages arrive after the night, and guessing them live from a wrist is
wrong too often (section 4). It doesn't use movement: this strap reports it by the minute, and late.

## 3. What that is worth: our replay

The rule was replayed on recorded nights: 31 people, one night each in a sleep lab, an Apple Watch's heart rate beside the lab's own sleep
scoring (Walch 2019). Set times every 5 minutes from five hours of sleep on: 819 of them, 26 people. The rule only saw the past. Nobody was woken by it.

| Window | Vibrates early | Finds a wake moment by itself | with luck included | Sleep lost when it does | Sleep lost, all mornings |
|---|---|---|---|---|---|
| 15 min (default) | 51% of mornings | 31% | 40% | 8 min | 4.3 min |
| 30 min | 75% | 47% | 52% | 18 min | 13.6 min |

A "wake moment" is a 30-second stretch the lab scored as awake or N1, at most one stretch away. A fixed time finds one in 22% of mornings [17 to 27].

- Ten seconds after the jump 51% of the people were awake or in N1 (22% wide awake), against 13% at a random moment. A minute after, 30%. So the
  vibration has to start at once, and a tap in that minute is no proof that someone is up.
- **About half of the early vibrations reach someone the lab still scored asleep.** After a jump out of REM sleep it is two in three.
- Smoothing hurts: 30 s more of it, and 15 minutes find 24% instead of 31%. A delay of 20 s cuts the good calls from 53% to 41%.
- A fixed jump of 9 bpm did as well. The personal one is an insurance: it did better only when the readings were smoothed further, which nobody knows about this strap.
- A trained model did no better. Live movement did a little (60% against 54% at 30 min), but this strap doesn't give it.

Limits: healthy people, one night each, another watch, thresholds chosen on the same nights. The strap may do worse. The dataset is ODC-By 1.0.

## 4. What the studies support

| Question | What was found | What the alarm does with it |
|---|---|---|
| Does a normal alarm hit deep sleep? | Rarely after a normal night: 4% [2 to 8] in the replay; none of 10 in Ogawa 2022, 2 of 31 in Sundelin 2024 | Never claims to avoid deep sleep |
| Does the stage you wake from matter? | In ordinary mornings three small studies saw no difference (Jewett 1999, Santhi 2013, Occhionero 2021). After short nights or naps, deep sleep makes the first minutes worse | Doesn't chase stages |
| Is it better to be woken when you are already waking? | In one study of 572 awakenings, people whose brain waves already showed it were less sleepy, outside REM sleep only (Stephan 2025). Nobody has shown it with heart rate | Uses heart rate as a bet, and says so |
| What does the heart do then? | It jumps, seconds before the brain wave (Togo 2006, Basner 2007). People a noise woke: about 30 bpm, for over a minute. People who woke by themselves on a quiet night: about 15. People who slept on: 9, the same as at random moments (Griefahn 2008) | Asks for 8 to 12 bpm over 10 s |
| Do smart alarms make mornings better? | **No study shows it.** 44 students added an app's smart alarm for a week: not perceived as effective, and their own ratings of their sleep didn't change (Jakowski and Stork 2022). An app checked in a lab: 14 of 17 awakenings in light sleep, too few to tell from chance (Bhat 2015). 100 people did report better mornings, without a control group and by the app's own maker (Fîntînari 2024) | Promises nothing. "Only on time" is one tap away |
| How long may the window be? | Nobody compared lengths. What is known is the sleep it costs (section 3) | 15 min by default, 30 at most |
| Does a wrist vibration wake people? | 18 healthy adults, 73 alarms: 94% got up enough to write down the time, half of them within 52 s; 5 of the 18 missed at least one. It vibrated for up to 10 minutes (Attali 2020) | The iPhone always comes after it |
| Which pattern, how strong? | Half a second on, half a second off is the only wrist pattern whose effect was measured in a sleep lab. Nobody compared a slow rise with a sudden start on the wrist, or pulsed with steady | Starts at full strength. Which of the two patterns wakes better on this strap is open (section 8) |
| When should the iPhone join? | Nobody tested it. Three quarters of Attali's answers came within 80 s | 2 min after the strap |
| Which sound? | At 85 dB nearly every healthy adult woke to any alarm sound (Smith 2020). Low square waves (400, 520 Hz) needed the least volume (Bruck 2009) | iOS's own alarm from iOS 26 on. Before, two low notes for half a minute (`SmartWakeTone`) |
| Can one tap show that you are up? | No: see the 30% above | "I'm up" quiets the iPhone; the strap still vibrates at the set time. A second tap in the app silences it too |

What helps mornings more than any alarm is enough sleep. The alarm says what an earlier vibration costs, next to the choice.

## 5. Evening, night, morning

1. **Saving** writes one alarm to the strap, in a slot of its own, on the chosen weekdays (or once), and reads it back. The iPhone's is given to iOS for two minutes later. If the
   strap doesn't hold it yet, the iPhone goes off at the set time itself.
2. **Skipping a morning** takes that weekday off the strap. iOS can't leave out one day of a weekly alarm, so the iPhone gets single ones for the four weeks after it. The next time the app
   runs after that morning, both are as before. Until the strap has its day back the iPhone doesn't wait for it, and a reminder in the evening asks to open the app.
3. **From ten hours before the set time** the night starts by itself the next time the app and the strap are both there: the app opened, the strap back in reach, a sync or a
   workout over, Sleep Focus, a Shortcuts action. An app that runs in that time keeps running, with the strap or without it (section 6). If the night hasn't begun, a reminder comes half an
   hour before the usual bedtime.
4. **During the night** the strap sends one heart-rate reading a second, and the app stays awake by playing silence (the `audio` background mode). That is the one thing that keeps iOS from
   suspending an app without a paid account's privileges for hours. It stops about three minutes after the iPhone's alarm, later when a skipped day has to go back to the strap. History syncs
   wait: in the background all night, and inside the window also the ones the person asks for.
5. **In the window** the rule may make the strap vibrate, once. Opening the app stops that vibration. "I'm up" ends listening and quiets the iPhone.
6. **At the set time** the strap vibrates on its own clock for up to a minute; a few taps on it stop it. Two minutes later the iPhone goes off.
7. **Afterwards** the night is closed: a record of what happened, the held-back sync, the strap's weekday put back if one morning was skipped.

## 6. If something fails, who wakes you

| What failed | The early vibration | At the set time |
|---|---|---|
| App closed or ended by iOS, iPhone restarted | no | strap and iPhone |
| Strap out of reach, Bluetooth off | no | strap and iPhone |
| Strap's battery under 20% | no, to leave it for the set time | strap and iPhone |
| Strap on the charger, not worn, or empty | no | iPhone |
| iPhone empty or off | no | strap |
| Key refused, another phone holds the strap | no | strap and iPhone |
| OpenCircuit's install expired (free Apple account, 7 days) | no | strap, and iOS's alarm as long as iOS keeps it: not tested |
| The app not running, and the iPhone idle for hours | no | strap on time; iOS's own alarm perhaps late (below) |
| Alarms not allowed in iOS | as usual | strap only, and the app says so |
| iOS refuses a new alarm | as usual | strap, and the iPhone's earlier alarm: it goes only when the new one is in place |
| The clocks change, or another time zone, and the strap wasn't connected since | as usual | iPhone at the set time; the strap by its old clock |
| Alarm changed or deleted in Zepp | as usual | iPhone at the set time; the app offers to save it again |

**iOS's alarms (AlarmKit) can be late.** A developer reproduced it with Apple's own sample, from iOS 26.0 to 27.0 RC: on idle test iPhones about one alarm in 3 to 5 was late, one of them 13 minutes, another
until the screen was touched 53 minutes later. Apple's answer: no known workaround ([thread 846063](https://developer.apple.com/forums/thread/846063), September 2026). Others see one go off at midnight now and then
([820388](https://developer.apple.com/forums/thread/820388)). So an app that runs in the ten hours before the set time stays awake until the iPhone has gone off, except with "Only on time" once the strap has the alarm. Alarms
keep their identifiers and only what changed is touched, which ended the midnight ones for one developer ([815714](https://developer.apple.com/forums/thread/815714)). And the app tells you to set the Clock app too on a morning
you can't miss.

## 7. Where it is

| Part | Files |
|---|---|
| The rule, the night as a value, settings, plans for both alarms (pure, tested on Linux too) | `ios/OpenCircuitKit/Sources/OpenCircuitKit/WakeMomentDetector.swift`, `SmartWake*.swift` |
| The one that puts it all in line, from any wake: `SmartAlarmController.refresh` | `ios/OpenCircuit/SmartAlarm/SmartAlarmController.swift` |
| The strap's alarm slot | `SmartAlarmStrapSlot.swift` |
| The iPhone's alarms: AlarmKit, or notifications before iOS 26 | `SmartAlarmPhone.swift` |
| Notices, silence, records of the nights, rehearsal | `SmartAlarmNotices.swift`, `SmartAlarmKeepAwake.swift`, `SmartAlarmNights.swift`, `SmartAlarmRehearsal.swift` |
| What the strap's session does for it: the night's heart rate, vibrations that must be answered, seeing Zepp log in and logging in again, seconds of extra time from iOS | `ios/OpenCircuit/Helio/HelioSession+SmartAlarm.swift`, `HelioConnection+SmartAlarm.swift`, `StrapNightHeartRate.swift`, `StrapCallPlayer.swift`, `StrapLoginWatch.swift`, `StrapExtraTime.swift` |
| The minute around the strap's own alarm, when nothing else is sent to it | `SmartAlarmLinkHold.swift` |
| What every screen says, in one place, and the dial | `SmartAlarmStory.swift`, `SmartAlarmDial.swift` |
| The page, the card and where they show up | `SmartAlarmView.swift`, `SmartAlarmHero.swift`, `SmartAlarmControls.swift`, `SmartAlarmCard.swift`, `SmartAlarmPlaces.swift` |
| Editing, the first time, the test, how it works, past mornings | `SmartAlarmEditSheet.swift`, `SmartAlarmFirstTimeView.swift`, `SmartAlarmTestSheet.swift`, `SmartAlarmHowSheet.swift`, `SmartAlarmMorningsView.swift` |

Rules for changing it:

- Only the person silences an alarm. By itself the app moves the iPhone's when the strap gets or loses its own, puts a skipped day back, and tries again what the strap hasn't confirmed. From a
  minute before the set time until the iPhone has gone off it does none of that.
- Everything works without HealthKit: AltStore installs the app without that entitlement.
- `ZeppKit` stays as it is (clean room, `docs/ZEPP_PROTOCOL.md`). Vibration patterns (`0x0018`) are never written to the strap.
- A night's file has the heart rates, the strap's battery and what the app and the strap did, with times. It stays on the iPhone for 7 days, out of backups, and leaves only when shared. The
  records of the last 60 mornings, each with the mean heart rate of every minute of the last hour, are among the app's settings, so the iPhone's backups have them.
- `audio` in `UIBackgroundModes` belongs to this fork. The App Store would refuse it for this use.

## 8. To check on a real strap

Nothing in this list has been tried yet.

1. Does the alarm stored on the strap go off, with Zepp open and with the iPhone off? (The test in the app takes three minutes.)
2. Does one night of heart rate a second leave enough battery? The page of past mornings shows the use of each night.
3. How late does the heart rate arrive? Sit still for 3 minutes, stand up at once, count the seconds until the number rises; five times. 20 s more than the watch of the replay costs a
   quarter of the good calls.
4. Does a jump mean the same here? After seven nights, count how many jumps come with movement in the strap's own minute log, in that minute or the one before: 74% in the replay, 19% by chance.
5. Steady or pulsed: which one do you feel sooner? The app plays only the steady one; `SmartWakePattern.pulsed` takes a build that chooses it.
6. Does the app survive the night on this iPhone? The night's file lists every gap, and for each connection the restarts and logins.
7. Is the iPhone's own alarm on time after a night with "Only on time", when nothing keeps it awake?

## Sources

Read for this page; "abstract" means only that much was open.

- Walch 2019, *Sleep* 42(12), [doi 10.1093/sleep/zsz180](https://doi.org/10.1093/sleep/zsz180); data: [PhysioNet, doi 10.13026/hmhs-py35](https://doi.org/10.13026/hmhs-py35)
- Basner 2007, *Sleep* 30(10):1349-61, [doi 10.1093/sleep/30.10.1349](https://doi.org/10.1093/sleep/30.10.1349)
- Togo 2006, *Clin Neurophysiol* 117(12):2597-603, [doi 10.1016/j.clinph.2006.07.314](https://doi.org/10.1016/j.clinph.2006.07.314)
- Griefahn 2008, *Sleep* 31(4):569-77, [doi 10.1093/sleep/31.4.569](https://doi.org/10.1093/sleep/31.4.569)
- Stephan 2025, *Curr Biol* 35(16):3812-24, [doi 10.1016/j.cub.2025.06.064](https://doi.org/10.1016/j.cub.2025.06.064)
- Jewett 1999, *J Sleep Res* 8(1):1-8 (abstract), [doi 10.1111/j.1365-2869.1999.00128.x](https://doi.org/10.1111/j.1365-2869.1999.00128.x)
- Santhi 2013, *PLoS One* 8(11):e79688, [doi 10.1371/journal.pone.0079688](https://doi.org/10.1371/journal.pone.0079688)
- Occhionero 2021, *Applied Sciences* 11(8):3354, [mdpi.com/2076-3417/11/8/3354](https://www.mdpi.com/2076-3417/11/8/3354)
- Ogawa 2022, *J Physiol Anthropol*, [PMC9804954](https://pmc.ncbi.nlm.nih.gov/articles/PMC9804954/)
- Sundelin 2024, *J Sleep Res*, [PubMed 37849039](https://pubmed.ncbi.nlm.nih.gov/37849039/)
- Bhat 2015, *J Clin Sleep Med* 11(7):709-15, [doi 10.5664/jcsm.4840](https://doi.org/10.5664/jcsm.4840)
- Jakowski and Stork 2022, *Somnologie* 26(4):244-51, [doi 10.1007/s11818-022-00395-z](https://doi.org/10.1007/s11818-022-00395-z)
- Fîntînari 2024, *World J Adv Eng Technol Sci*, [paper](https://wjaets.com/sites/default/files/WJAETS-2024-0087.pdf)
- Attali 2020, *Chron Respir Dis* 17, [doi 10.1177/1479973120983331](https://doi.org/10.1177/1479973120983331)
- Bruck 2009, *J Sleep Res* 18(2):196-203 (abstract), [doi 10.1111/j.1365-2869.2008.00710.x](https://doi.org/10.1111/j.1365-2869.2008.00710.x)
- Smith 2020, *Inj Epidemiol* 7:51, [doi 10.1186/s40621-020-00279-6](https://doi.org/10.1186/s40621-020-00279-6)
