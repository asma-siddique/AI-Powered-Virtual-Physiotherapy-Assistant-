# Notification preferences: the API the app expects

The app's Notification settings screen (SCRUM-424, SCRUM-425) is built and
tested against a fake repository. The server side is SCRUM-426 and does not
exist yet. Until it does, the screen says "Notification settings are not
available yet" (it treats a 404 that way) and every notification is still
sent.

App code: `frontend/lib/features/notifications/notification_preferences.dart`
(`ApiNotificationPreferencesRepository`).

## Read

`GET /notifications/preferences` (signed in, any role)

```json
{
  "preferences": [
    {"kind": "plan_updated", "in_app": true, "push": false}
  ]
}
```

- `kind` is one of the names in `backend/app/notifications.py`.
- A kind that is missing counts as on in both channels, so an empty list is
  a valid answer for someone who has never changed anything.

## Save one kind

`PUT /notifications/preferences/{kind}`

```json
{"in_app": true, "push": false}
```

Answers with what is now stored for that kind, in the same shape as one
item of the list above. The app shows that answer, so the server is free
to refuse part of a change.

- `security_lockout` and `security_password_changed` are always sent. The
  app never offers to turn them off; the server should refuse it too
  (422) and keep sending them.
- A kind the person's role never receives: 422.
- Errors use the usual `{"code", "message"}` body; the app shows the
  message under the switch and puts the switch back.

## Which roles see which kinds

The app lists for each role only the kinds the server sends to it (taken
from where each kind is sent in `backend/app`). See `notificationKinds` in
the file above.

## Not covered here

Push delivery itself (Firebase, SCRUM-205 and SCRUM-388). "Device alert"
on the web today means the browser's own notifications while the app is
open (`core/alerts/desktop_alerts.dart`), and the screen tells the person
when their browser has blocked them.
