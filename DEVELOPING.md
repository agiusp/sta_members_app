# Developing the online app (local only)

The STA Members App lives in `app/` (web pages) and `supabase/` (database, access rules and server functions). For now it runs only on your Mac. Nothing here is online, and no real emails are sent.

The standalone scheduler (`index.html` at the top level) is unchanged and still works on its own.

## One-time setup

- **Colima** (free Docker runtime), installed with `brew install colima docker` and started automatically with `brew services start colima`. Give it at least 4 CPUs and 6 GB of memory by setting `cpu: 4` and `memory: 6` in `~/.colima/default/colima.yaml`, then running `brew services restart colima`. With Colima's default 2 GB, Supabase stalls and invite emails can arrive with dead links.
- The Supabase parts this app doesn't use (realtime, file storage, log analytics) are switched off in `supabase/config.toml` to save memory.
- **Supabase CLI**, installed with `brew install supabase/tap/supabase`.

## Starting it

From this folder:

```
supabase start                                   # database, sign-in, test inbox
scripts/serve.py                                 # serves the pages (never cached)
```

Then open:

| Page | Tab | Address |
|---|---|---|
| Member sign-in | | http://127.0.0.1:3000/app/ |
| News | | http://127.0.0.1:3000/app/news.html |
| Sunday Doubles | Sign-up | http://127.0.0.1:3000/app/signup.html |
| | Court Assignments (from Saturday 8pm) | http://127.0.0.1:3000/app/courts.html |
| | Game Review | http://127.0.0.1:3000/app/review.html |
| Casual Play | | http://127.0.0.1:3000/app/casual.html |
| My Rating | My Rating | http://127.0.0.1:3000/app/rating.html |
| | Report a game | http://127.0.0.1:3000/app/rating-report.html |
| | How it works (the maths and its sources, for players) | http://127.0.0.1:3000/app/rating-how.html |
| Leagues, Tournaments (once switched on, and only while there is one to sign up for or follow) | | http://127.0.0.1:3000/app/events.html?kind=league, ?kind=tournament |
| Developers (only developers see this tab) | Members | http://127.0.0.1:3000/app/members.html |
| | Sunday Program (This week with the test clock and contacts, Past Play, Player Reviews) | http://127.0.0.1:3000/app/developer.html |
| | Scheduler | http://127.0.0.1:3000/app/scheduler.html |
| | Ratings (all games, each player's rating history, disputes) | http://127.0.0.1:3000/app/dev-ratings.html |
| | Leagues and Tournaments (create one, announce it, email invitations, sign-ups) | http://127.0.0.1:3000/app/dev-events.html |
| | Settings (App: branding, features on/off, backups; Sunday Doubles; Casual Play) | http://127.0.0.1:3000/app/settings.html |

| Tool | Address |
|---|---|
| Test inbox (catches every email the app sends) | http://127.0.0.1:54324 |
| Database dashboard (Supabase Studio) | http://127.0.0.1:54323 |

Stop with `supabase stop` and Ctrl+C in the web server's terminal.

## Test data

`supabase/seed.sql` loads fictitious players only (from `sample_data.csv`, plus 16 more), two past Sundays of play history (from `fictitious_past_play.csv`) for the ball roster, and a developer account `dev@example.com`. Zack Baker is linked to Yara Green's account, to test family members. **Never put real member data in this repo.** It is public.

To get in as the developer:

1. `scripts/invite-first-developer.sh dev@example.com`
2. Open the test inbox, open the invite, and click **Accept the invite**.
3. Set a password (at least 10 characters).

From the Developers page you can invite the fictitious members (their invites also land in the test inbox), set the number of courts, and use the **test clock** to pretend it's, say, Saturday 11:59am.

To test a busy week, use **Simulate sign-ups** in the Developers page's test panel. It signs up any number of random fictitious players (there are 43), one minute apart. **Clear this week's sign-ups** undoes it. Both only work in test mode.

`supabase db reset` wipes the local database and reloads the test data. Accounts created before the reset stop working, and old invite links in the test inbox go dead.

## Emails and schedule

- **Wording:** developers edit every email in the app, under **Developers > Settings** (Sunday Doubles emails under Sunday Doubles Settings > Email settings, Casual Play emails under Casual Play Settings, the invitation under App settings). Every email except the invitation has an On/Off switch (`email_switches`; no row means On), and the timed-tasks function skips emails that are Off. Edits are saved in the database and used from the next email. The default wording, used until an email is edited and after **Reset to default**, is in `supabase/functions/_shared/default-emails.ts`. The page can also show all emails as one printable document.
- **Timing:** the same page sets the day and time of every deadline and timed email (sign-ups open and close, the Saturday developer emails, the player emails, the late-lock cutoff), plus on/off switches for the optional emails. The conditions (for example, "only if nothing is locked yet") are fixed in `claim_due_tasks` in the database.
- **Timed tasks:** the `timed-tasks` function sends whatever is due. Online, `pg_cron` calls it every minute (`run_timed_tasks()`, job `timed-tasks`), but only once the project has two Vault secrets: `timed_tasks_url` (`https://<project ref>.supabase.co/functions/v1/timed-tasks`) and `timed_tasks_key` (the project's secret key, `sb_secret_...`). Without them the job does nothing, so local copies, the tests and the demo are unaffected. The secret key isn't a JWT, so `timed-tasks` is deployed without the gateway's JWT check (`[functions.timed-tasks]` in `config.toml`); the function checks every caller itself. Locally, set the test clock and click **Run timed tasks now** on the Developers page.
- **Where emails go:** locally, every email lands in the test inbox, whatever the address. Online, they go through Brevo, with the `BREVO_API_KEY` secret, from the address in the `EMAIL_FROM` secret (just the address, e.g. `noreply@mail.statennis.com`; the sender name is the program name). Brevo's free plan sends up to 300 emails a day, counting each recipient, and the app sends each member their own email; a bigger club would need a paid plan or a different provider (`supabase/functions/_shared/send-email.ts` is the only place to change). "Forgot password" emails are sent by Supabase itself, through Brevo's SMTP server once it is set as the project's custom SMTP (Authentication > Emails > SMTP Settings).
- **Restart after changing function code:** after editing or adding anything under `supabase/functions/`, run `supabase stop && supabase start`. The local function runtime caches the code.
- **Migration gotcha:** Supabase's migration tool can misread a `case ... end` expression inside a function's `if` condition. Use `if`/`else` with a variable instead.

## Pages and look

Every page shares one header, built by `STA.initPage()` in `app/common.js`: the logo, the app name, the menu (News, Sunday Doubles, Casual Play, and Developers for developers only) and a link to the club website. A page says where it belongs with `<body data-section="sunday" data-tab="courts">`; the menu and tabs are listed in `SECTIONS` in `common.js`. Pages for members send signed-out visitors to the sign-in page, which brings them back after signing in.

The look follows the club website (statennis.com): Playfair Display headings, small spaced-out capitals in the menu, and the logo's navy (`--accent`) and tennis-ball yellow (`--ball`), set in `app/styles.css`.

**News:** developers post, edit and delete announcements right on the News page. Members only read them. Posts are in the `news` table and only change through `dev_save_news` / `dev_delete_news`.

**Scheduler, Upload my players:** besides **Sunday Doubles** (this week's sign-ups, locked and emailed as before), the Scheduler can arrange any group of players: a CSV or tab-separated .txt file (column 1 name, 2 play level, 3 sex) or pasted lines of "name, level, sex". It uses the same Organized Play options; ball-bringers are picked at random. Nothing is saved to the database or emailed; the list is remembered in that browser only, and the courts can be copied as text or printed.

**Sunday Program, Past Play:** the play history as a table like the club's Past Play sheet: one row per player, one column per Sunday of the season, each cell the court they were on with `*` if they brought the balls (e.g. `3*`) and `NS` for a no-show. Each week's column comes from the Scheduler (`assignments`) once its courts are final (locked, and the 8pm player emails due), and developers can't change courts or ball-bringers there. They can only mark no-shows (`dev_set_no_show`, `assignments.no_show`); no-shows are left out of the Scheduler's play history. **Upload a past season** reads a CSV or tab-separated file in the sheet's layout (name, then one column per Sunday headed by its date; cells like `3`, `3*`, `3 NS`) into `past_play_uploads` (`dev_upload_past_season`). Uploads are only for seasons before the app: all Sundays past, not overlapping another season or any Sunday the app has; uploading a season again replaces it. Rows are kept by name; names matching a player in the app also feed the Scheduler's history. **Download (CSV)** saves the table as shown, in the same layout, so it can be uploaded again. The table comes from `dev_past_play`.

**Scheduler, ball-bringers:** each player shows, after their name, sex and level, a purple count of the times they brought balls this season, with a red ★ if they brought them the last Sunday played and a pink ★ for the Sunday before (e.g. `(2★)`). The automatic ball-bringer on each court avoids whoever brought balls the last Sunday played, then the Sunday before, then picks the fewest times this season, then longest since last bringing them, then fewest overall, then earliest sign-up.

**Sunday Program, Player Reviews:** every Game Review, for developers only (`dev_player_reviews`): Name and Partner as "name - level", Date, Opponents, Game Rating (1 to 5), and Set 1 to Set 4 scores starting with the player's team (N/A for sets not played; a Set 5 column appears if anyone played five sets). If partners changed between sets, each is listed with its sets. Dates are MM-DD-YYYY. Levels are current levels. **Download (CSV)** saves the table as shown. Kept for a later player-rating update.

**Casual Play:** members post when they're free to play (1, 1.5 or 2 hours, 6am to 9pm Eastern, up to 4 weeks ahead), choosing whether to show their name and whether to share their contact info for that time ("Show my name for this time", ticked by default, and "Share my contact info for games", Yes by default). There are no account-wide defaults on the page any more; the top panel only has the levels to show and "Email me when players' times line up with mine". In a time's "Possible games" box, the heading gives the time and day, and a line in the box's color separates it from Doubles and Doubles from Singles. They see when others at their 1 or 2 chosen levels are free, as half-hour cells shaded by how many players are available; others see each player's sex and level, and the name only if shown. Two times line up when they share at least an hour, the levels suit each other both ways, and they're on different accounts (`casual_pairs`). On the calendar, a member's own time gets a bright orange ring where another player's time lines up (a possible singles game) and a green ring where three other players who all line up with it and with each other share the same hour (a possible doubles game, `casual_doubles`). Clicking a ringed half hour lists the possible games. Contact info only goes between players who share it for those times: when everyone in a game shares, each of them sees the others' email addresses, and clicking the ring copies them (or **Copy email addresses** / **Write email**). A player who shares can click **Email them** to have the app email the players in the game who don't share (`casual_invite` in the database checks and records it, once per time, game and player in `casual_invites`; the `casual-invite` function sends it straight away, using the "a player would like to set up a game" email). With more than 3 possible doubles partners, the member ticks the 3 to play with. There are no fixed matches; the players decide among themselves. Players who tick "Email me when players' times line up with mine" also hear by email: a player who shares is emailed whenever a new player who also shares lines up, with everyone's names and email addresses (new players marked, plus a count of players who don't share); a player who doesn't share is emailed whenever a new player lines up, with a link to share for that time. `casual_told` records who has been told about whom. These emails wait until both times have been posted for the waiting time in Settings > Casual Play Settings (`settings.casual_email_delay_minutes`, 2 hours by default), so a time posted by mistake can be taken back first, and go out through `timed-tasks` (`claim_casual_emails`). Everything goes through the `casual_*` functions; the tables can't be read or changed directly.

**My Rating:** every Active member's play rating on the NTRP scale, shown as the official 0.5 level (e.g. 3.0) and the rating to two decimals (e.g. 3.15). Other players never see a rating: `my_rating()` returns the signed-in member's own history and nothing about anyone else's rating. Developers can look up any player's (Developers > Ratings > **Player history**, `dev_rating_history`, the same summary and history as `my_rating`, from `rating_summary`), and `rating-how.html` tells players so. Developers see each member's official level as **Dynamic Level** in the Members table (`rating_dynamic_levels()`: the Level to the nearest 0.5 until results move it), and the Sunday Doubles Scheduler and Sunday Program > This week use it instead of Level (`dev_scheduler_data`, `dev_week` through `scheduler_levels()`; players without a number in Level keep their Level). While Ratings are switched off, `scheduler_levels()` is empty and they use Level. Casual Play still uses Level. Everyone starts at their level in the Members table (`players.rating_start` once Dynamic Level has been copied into Level; see below). Ratings aren't stored: `rating_replay()` works them all out from the counted results in `rating_results`, oldest first, every time, so a late confirmation, a corrected score or a changed level fixes everything after it. Each result moves a player by step size × weight × (share of games won − expected share): expected share is `rating_expected` (every 0.5 of a gap doubles the odds; a doubles side is the partners' average), step size `rating_k` (0.8 ÷ (results so far + 5)^0.4), weight `rating_weight` (full from 20 games). The official level is the rating to the nearest 0.5 (`rating_nearest`), and only changes once the rating is 0.1 past a halfway point: 3.5 to 4.0 at 3.85, 3.5 to 3.0 below 3.15 (`rating_official`). **These numbers are explained to players on `rating-how.html`: change both together.**

Results come from Sunday Doubles Game Reviews (`submit_review` calls `rating_sync_review`: each group of sets with the same partners is one result; an opponent's matching review confirms it, a different score from anyone on the court disputes it, and the reporter editing their review makes it wait again) and from **Report a game** (`report_rating_game`: day, singles or doubles, casual play or a league, Active members, last 30 days). A league game is for a league under Leagues and Tournaments (`rating_results.league_id` references `events`): every player in it must have signed up for the league, and it must be on one of its days of play; `rating_leagues()` offers the leagues the member signed up for whose play has started and ended at most 30 days ago, and none while Leagues and Tournaments is switched off. Players answer with `answer_rating_result` (each answer is kept in `rating_confirmations`); while a member has results waiting for their answer (`rating_needs_answer`), My Rating and Report a game show only those. A reported game counts only once every other player in it, partner included, has confirmed it. A Sunday result needs one opponent, and counts on its own 7 days after it was reported (`rating_counted`). Disputing means proposing the score you think is right (`answer_rating_result` with `p_sets`; `rating_propose`): it becomes the current score, the confirmations are cleared, and the other players (the earlier proposer included) are asked again, back and forth until everyone confirms one score. A Game Review with a different score proposes it the same way (`rating_sync_review`). Every score proposed is kept in `rating_proposals` and shown to the players. The 3rd dispute (`rating_disputes` counts proposals by a different player from the one before) sends the game to the developers instead (status `developers`; players are no longer asked). Those games, then any still going back and forth (`rating_disputed`), show in Developers > Ratings > Disputes, where a developer can settle them (`dev_resolve_rating`: count the current score, count a corrected score, or don't count). The player who first reported a game can withdraw it until it counts. Developers see every result there with each player's answer, filters and a CSV download (`dev_rating_games`). Clicking a player's name there opens their Player history. The **What if?** box (`rating_preview`) works out a made-up result from numbers typed in. In test mode, developers can add made-up results for themselves on My Rating (`dev_simulate_rating_results`, marked `simulated`) and remove them all (`dev_clear_simulated_ratings`).

**Leagues and Tournaments** (switched on under Settings > App settings; it starts Off): developers create a league or tournament under Developers > Leagues and Tournaments with its type, name, description and format (required), when and where it's played (first and last day of play, a time such as "Wednesdays 7:00-9:00 PM", a location), optional rules, and sign-up period (US Eastern; `events`, `dev_save_event`; sign-ups must close by the last day of play). Saving can also post or update its announcement on the News page (`events.news_id`, through `dev_save_news`); the announcement's text is written from the details until the developer changes it. Members have separate **Leagues** and **Tournaments** tabs (`events.html?kind=`), each shown only while the member can sign up for one of that kind, or is signed up for one whose last day of play hasn't passed, to follow it (`event_visible`; `my_access().events` from `event_tabs()`). The status runs `upcoming`, `open`, `closed` (sign-ups closed, play not over), `finished` (`event_status`). One open for sign-up that the member hasn't signed up for and hasn't yet seen on its page is **new** (`event_is_new`): the tab gets a New badge and every other page a green strip naming it, until the member opens the tab (`events_list(p_kind)` marks the open ones as seen in `event_seen`). The page itself (reached from a News post or email link) also lists the ones coming up, whose sign-ups haven't opened, so an early announcement doesn't lead to an empty page. A new one's News text links straight to it (`?kind=...&event=id`). Developers get every one from `events_list`, marked `visible: false`, so "See it as members do" works for any of them. On the tab members sign up, with an optional note only developers see (e.g. a partner's name), or withdraw, while sign-ups are open on the app's clock (`event_signup`, `event_withdraw`, `event_signups`). Members see who has signed up, by name. Developers can add or remove anyone at any time (`dev_event_signup`), download the sign-ups as CSV and copy their email addresses. To invite members, a developer chooses all members who use the app and haven't signed up, or ticks members, and the `event-invite` function sends the "Leagues and Tournaments: invitation to sign up" email straight away (`dev_event_invite` checks and records each one in `event_invites`; at most 300 at a time, Brevo's free daily limit). Only Active members who have accepted their app invitation can be emailed. The email's wording is under Settings > App settings, and it has no On/Off switch. Deleting one (`dev_delete_event`) also deletes its sign-ups and its News post. These are also the leagues players report rated games for (see My Rating). A league's **standings** (`event_standings`: games that count; won by more sets, then more games) show on its Developers page and, once sign-ups close, to members on their Leagues tab. A league with reported games can't be deleted or changed into a tournament (`events_keep_league`). Before this, leagues were a list under Developers > Ratings (`rating_leagues`); migration `20261209000000` turned them into leagues here, signed up the players in their games, and kept the games.

**Copy Dynamic Level into Level** (Settings > App settings, shown while Ratings are on; `dev_copy_dynamic_levels`, with a preview first): sets each member's Level to their Dynamic Level, recommended once a season, at its end or before the next one starts. Since ratings are replayed from each player's starting level, copying would otherwise count old results twice; so the copy keeps the old starting level in `players.rating_start` (trigger `players_rating_start`, which the copy marks with the `sta.copying_levels` setting), and nobody's rating moves. Any other change to a Level (by hand, or uploading the member list) clears `rating_start`, so that rating restarts from the new Level, as before. `settings.levels_copied_at` records the last copy.

## Switching features off

Casual Play, Ratings and Leagues and Tournaments can each be switched off under **Developers > Settings > App settings** (`settings.casual_on`, `settings.rating_on`, `settings.events_on`, `dev_save_features`), so the club can launch with Sunday Doubles alone and roll the others out later. Off means off for everyone, developers included. `my_access()` reports each, and `common.js` (`feature` on a section or tab in `SECTIONS`) leaves them out of the menu; a page opened from an old link shows the "Not available yet" App Message. The database doesn't refuse calls to those functions: switching off is about what the app shows and sends, not about access to anyone's data.

- **Casual Play off:** no Casual Play menu or Casual Play Settings tab, and no Casual Play emails (`timed-tasks` doesn't claim them; `casual-invite` refuses).
- **Ratings off:** no My Rating menu, no Developers > Ratings tab and no Dynamic Level column in the Members table. The Scheduler and This week use Level (`scheduler_levels()`). Sunday Game Reviews work as usual and still record results (`rating_sync_review`), and those count after 7 days as usual, so ratings are ready when it's switched on.
- **Leagues and Tournaments off** (the default): no Leagues and Tournaments menu or Developers tab, and no invitation emails (`dev_event_invite` refuses). Its News posts stay on the News page.
- The default invitation email mentions Casual Play: edit it under Settings > App settings while Casual Play is off.

## Backups

The free Supabase plan keeps no backups, so the app makes its own (`backup_data()`): every table as JSON, except the Demo inbox. Sign-in passwords aren't included; they live in Supabase's sign-in service.

- **Weekly email:** under Settings > App settings, developers set a private address (`settings.backup_email`). From Monday 2am US Eastern, the next timed run emails a zip of the backup there, once a week (`claim_backup()`, logged in `email_log` as `backup`). **Email a backup now** sends one straight away (`dev_request_backup`). Use a club address several organizers can reach, and delete old backups now and then.
- **Download:** **Download a backup** saves the same JSON from the browser (`dev_backup`).
- **Restore:** `scripts/restore-backup.mjs` loads a backup (the .zip from the email or a downloaded .json) through `restore_backup()`, which only the service role key can call. Into a project with no players it just loads; otherwise it needs `--replace` and overwrites every table in the backup. It all happens in one go, so a failure changes nothing. It also switches test mode and demo mode off. Members whose sign-in accounts aren't in the project (a new project) show as Pending in the Members table: send their invites again.

      SUPABASE_URL=https://<ref>.supabase.co SUPABASE_SERVICE_ROLE_KEY=sb_secret_... \
        node scripts/restore-backup.mjs backup-2026-10-26.zip [--replace]

  To restore into a new project, create it, push the migrations (`supabase db push`) and deploy the functions first.

## Branding (settings)

Developers set the **app name**, **brand color**, **logo** and **club website** under **Developers > Settings > App settings**. They're stored in the `settings` table and shown on every page (including the sign-in page, through the public `branding()` function), in tab titles, as `{{program_name}}` in emails, and as the email sender name. A name like "STA - STA Members App" shows as "STA" with "STA Members App" under it. Without an uploaded logo, the club logo in `app/img/sta-logo.png` is used. The uploaded logo is shrunk in the browser and stored as a small PNG/JPEG/WebP data URL, so no file storage service is needed.

## Members and access

Developers keep the **Members Table** (Developers > Members): one row per person, each with their own email address (`players.account_email` is unique). Columns: Name, Email, **Membership** (Active/Inactive, `accounts.membership_current`), **Sunday Doubles** (Yes/No, `players.sunday_doubles`), **App Access** (filled in by the app: Yes once the member accepted the invitation, otherwise "Pending STA Member App Invitation" or "Invited"), plus Level, **Dynamic Level** (read-only, from My Rating; see below), sex and Developer. Changes go through `dev_save_member`; the table comes from `dev_members`.

- **Inactive** members can sign in but see only the dues message (`my_email()` is null for them, so every member function refuses them). Marking them Active restores access. Inactive members can't be invited, and developers must be Active.
- **Sunday Doubles** (sign-up, courts, game review, the Monday play-invite) is only for Active members with Sunday Doubles = Yes (`my_sd_email()`). Everyone Active gets News and Casual Play.
- **New members** start as "Pending STA Member App Invitation" until a developer clicks Send Invite. Their email can be changed until they've joined.
- The messages members see on the pages (Inactive, not approved for Sunday Doubles, sign-in, sign-up deadlines, courts, game review, Casual Play, News) are editable in **Settings > App Messages**. Defaults are in `MESSAGES` in `app/common.js`; edits are in the `app_messages` table (`dev_save_app_message`), readable by anyone through `app_messages()`. Pages use `STA.msg(key, values)`. Short error messages from the database functions are not editable there.
- Pages ask `my_access()` what to show: the menu hides Sunday Doubles from members not approved for it, and Inactive members see only the dues message.

## Demo

A demo copy uses made-up players only (`scripts/demo-seed.mjs`, which refuses to run on a database with any address not ending in @example.com). It includes My Rating games and leagues from `scripts/demo-ratings.mjs`, which can also be run on its own to add them to a demo seeded before My Rating. It turns on demo mode (`settings.demo`): emails are kept in the **Demo inbox** page instead of being sent, and every page says it's a demo. It also turns on test mode with the clock on the Thursday before the next Sunday, and switches off two-step sign-in for the demo developer. Demo sign-ins are alice.johnson@example.com (member) and dev@example.com (developer), with the password in `DEMO_PASSWORD`, which is kept out of the repo.

- **Local demo copy:** `DEMO_PASSWORD=... scripts/demo-copy.sh` starts a separate copy (Supabase on ports 546xx, pages on http://127.0.0.1:3100/app/) and fills it. `scripts/demo-copy.sh stop` stops it. Your own local copy is untouched.
- **Online demo:** a separate Supabase project with the pages on GitHub Pages. `app/config.js` points pages served from github.io at it, and pages on your Mac at the local copy.

The slides in `slides/` (served at /slides/) are screenshots of the local demo copy.

## Two-step sign-in for developers

Developer powers need a sign-in confirmed with a 6-digit code from an authenticator app (Google Authenticator, Microsoft Authenticator, or the iPhone Passwords app). Members aren't affected. The first time a developer opens a Developers page, `two-step.html` shows a code to scan; after that it asks for the current code once per sign-in. The database enforces it: `is_developer()` is only true for a confirmed sign-in, so a stolen developer password alone can't change anything.

`settings.dev_two_step` switches this off, and only the database itself can change it. The automated tests switch it off, except `tests/twostep.test.mjs`. Online it must stay on.

If a developer loses their phone, remove their two-step sign-in in the database (locally in Supabase Studio at http://127.0.0.1:54323, online in the Supabase dashboard's SQL editor), and they set it up again at their next visit:

    delete from auth.mfa_factors where user_id = (select id from auth.users where email = 'their.email@example.com');

## Security

- Members can't read or change tables directly. Everything goes through the app's functions, which check who is asking. Sessions, seasons and settings are readable by developers only.
- There is no public sign-up: accounts exist only for invited members.
- Casual Play: each player can have at most 40 upcoming times, re-posting a time doesn't email the same players again, and a member can have the app email a player about a game only once per time, game and player, so one member can't flood others with emails.
- Before going live: keep test mode off and never load the test data online; point `app/config.js` at the online project; turn on TOTP two-step sign-in, 24-hour email links (`otp_expiry`), no public sign-up, and the allowed redirect address in the online project's Authentication settings, matching `supabase/config.toml`; add the two Vault secrets for the timed tasks; set the backup email address.
- Free Supabase plan: a project pauses after a week with nobody using it, which can happen over the winter. Before each season, open the Supabase dashboard and click **Restore project** if it's paused. Nothing is lost while it's paused, but Supabase may not let a project that has been paused for more than 90 days be restored from the dashboard. Then restore the latest backup into a new project (see Backups).

## Automated tests

```
tests/run.sh
```

To test **without touching your own local data**, run `scripts/test-in-copy.sh` instead. It runs the same tests in a separate copy of the app (its own Supabase on ports 544xx, files in `~/.doublesup-test-copy`) and stops it afterwards.

`tests/run.sh` resets the local database before each test file, then walks through invites, sign-in, sign-ups, the waitlist, the Monday and Saturday deadlines, the access rules, locking courts in the Scheduler, including replacements and the 8pm cutoff, and (`golive.test.mjs`) the feature switches, Player history, and backups: the weekly email, its zip, and restoring it with the script. The tests refuse to run against anything other than the local Supabase. Because they reset the database, restore your private local setup afterwards.

## Test mode

The test clock only works while `settings.test_mode` is on, which the local test data switches on. The app itself cannot switch it on. Online, it stays off.
