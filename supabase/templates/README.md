# Sign-in e-mails in Mongolian

The subject is in each file's first line. Paste a file's body into Supabase >
Authentication > Emails > Templates (possible only after custom SMTP is on):

| File | Template |
| --- | --- |
| `recovery.html` | Reset password |
| `confirmation.html` | Confirm sign up |
| `email_change.html` | Change email address |

The button is `{{ .ConfirmationURL }}`: it opens the app through
`com.nightowl.ub://login-callback/`, so it must be pressed on the phone that
asked for it.
