# Sign-in e-mails in Mongolian

The subject is in each file's first line. Paste a file's body into Supabase >
Authentication > Emails > Templates (possible only after custom SMTP is on):

| File | Template |
| --- | --- |
| `recovery.html` | Reset password |
| `confirmation.html` | Confirm sign up |
| `email_change.html` | Change email address |

`confirmation.html` shows `{{ .Token }}`, the code the app asks for after signing
up (`EmailCodeScreen`); it stands in the subject too. The app takes codes of 6
to 10 digits; 6 is best (Authentication > Sign In / Providers > Email > Email
OTP length). Its small link is only for builds without that page (iPhone up to
40): take the line out once nobody has them.

The button of the other two is `{{ .ConfirmationURL }}`: it opens the app through
`com.nightowl.ub://login-callback/`, so it must be pressed on the phone that
asked for it.
