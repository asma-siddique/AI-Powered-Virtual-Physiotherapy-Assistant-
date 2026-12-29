# The Android app and hosting

The same Flutter app runs in a browser and as an Android app. This page says
what is in the Android app, how to get it onto a phone, and how to put the API
online so the phone can reach it from anywhere.

## What the phone does itself

| | In the browser | On Android |
|---|---|---|
| Camera and pose tracking | `web/pose_bridge.js` | `PoseCamera.kt` |
| Spoken coach and tones | `web/voice_bridge.js` | `SpokenCoach.kt` |
| Saving reports, picking files | `web/file_bridge.js` | `DeviceFiles.kt` |
| Alerts | `web/alert_bridge.js` | `PhoneAlerts.kt` |

The Kotlin files are in `frontend/android/app/src/main/kotlin/`. Everything
else (screens, counting, scoring, messages) is the same Dart code. Both use
the same pose model, and the camera's picture never leaves the phone.

Good to know:

- Android 7 or later. The camera is asked for when the first session opens.
- Back goes from any page to the home page, and from there out of the app. In
  a running session it asks before ending it.
- The phone may be held upright or on its side; the exercise may be continued
  after turning it.
- Alerts appear only while the app is running. Alerts to a closed app need
  Firebase (SCRUM-60, SCRUM-405) and are not built.
- The iOS app still shows a message instead of the camera; building it needs
  a Mac.

## 1. Put the API online (once)

Two free accounts: Supabase keeps the data, Render runs the API.

**Supabase** (https://supabase.com)

1. New project. Region: **Southeast Asia (Singapore)**. Let it generate the
   database password, only letters and digits, and keep it somewhere safe.
2. **Turn the Data API off** (it is offered while creating the project; later
   under the project's API settings). The app never uses it, and it would be a
   second way to the patients' data, past this API's checks.
3. Press **Connect**, choose **Session pooler**, and copy the address. It
   looks like
   `postgresql://postgres.abcd:[YOUR-PASSWORD]@aws-0-ap-southeast-1.pooler.supabase.com:5432/postgres`.
   Put the password in place of `[YOUR-PASSWORD]`. The "Direct connection"
   address does not work from Render.

**Render** (https://render.com)

1. New > **Blueprint**, and choose this repository and the branch to publish.
   `render.yaml` holds the settings. The repository's owner has to allow
   Render to see it, so this step is easiest for them.
2. Render asks for three values:
   - `DATABASE_URL`: the Supabase address from above
   - `FIRST_ADMIN_EMAIL` and `FIRST_ADMIN_PASSWORD`: the first person who can
     sign in, as an admin
3. After some minutes open `https://<the name Render gives>.onrender.com/health`.
   It must say `{"status":"ok"}`.

Sign in as that admin and let the others in from there: physiotherapists apply
in the app and are approved by the admin, and they invite their patients. Then
remove `FIRST_ADMIN_PASSWORD` from Render's environment.

**GitHub**: Settings > Secrets and variables > Actions > **Variables** > New
repository variable: `API_BASE_URL` =
`https://<the name Render gives>.onrender.com/api/v1`. The next Android build
uses it, and so does the web app when it is published.

What the free plans mean:

- Render's API falls asleep after about 15 minutes without use. The next
  person waits up to a minute; the app allows for that.
- Session reminders are sent by the API, so none go out while it sleeps.
- Supabase pauses a free project after about a week without use; it is woken
  from its dashboard.
- Do not put real patients' data there: this is a demo.

## 2. Get the app onto a phone

1. On GitHub: **Actions** > **Android app** > the newest green run on `dev` >
   **Artifacts** > `PhysioAI-android`. (You must be signed in to GitHub.)
2. Unzip it and send `PhysioAI.apk` to the phone.
3. Open it on the phone and allow installing from that app when asked.

If Android says the app was not installed, remove the old PhysioAI first: it
was built on another computer and has another signature.

The app talks to the address in `API_BASE_URL` **at the time it was built**.
After changing the variable, run the workflow again (Re-run all jobs).

## 3. Try it with the API on a laptop

Without any hosting, with the phone on a USB cable and USB debugging on. The
laptop needs the Android SDK (it comes with Android Studio).

```
cd backend
python -m uvicorn app.main:app --port 8000
```

In a second terminal:

```
adb reverse tcp:8000 tcp:8000
cd frontend
flutter run --release
```

`adb reverse` makes the phone's own port 8000 lead to the laptop; run it again
after unplugging the cable. The APK from GitHub works this way too, as long as
`API_BASE_URL` is not set.

Over WiFi instead (same network, debug build only: a release build refuses
unencrypted addresses other than the phone itself):

```
python -m uvicorn app.main:app --host 0.0.0.0 --port 8000
flutter run --dart-define=API_BASE_URL=http://<the laptop's address>:8000/api/v1
```

The first Android build downloads the pose model (5.5 MB) and needs the
internet.

## 4. What to check on a real phone

GitHub runs the camera, tracker, speech and alerts on an emulator, which has
no person in front of it. These need a phone:

- [ ] Sign in, and stay signed in after closing the app
- [ ] The camera check finds you, and the drawn skeleton lies on your body
- [ ] Moving your right arm moves the right one on screen (like a mirror)
- [ ] Repetitions are counted, upright and with the phone on its side
- [ ] The coach speaks, and the mute button silences it
- [ ] The screen stays on during a session
- [ ] A phone call or switching apps in the middle, then coming back
- [ ] Refusing the camera shows how to allow it, and Try again works
- [ ] A physiotherapist saves a report and opens the PDF
- [ ] An older or cheaper phone: does it say tracking is too slow?

If the camera shows but nobody is found, look at the phone's log:
`adb logcat -s "PhysioAI pose"`.
