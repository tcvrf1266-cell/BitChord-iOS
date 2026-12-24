# BitChord for iOS: privacy

*[Italiano più sotto](#bitchord-per-ios-privacy)*

BitChord for iOS is a music player that runs entirely on your device. This page says what it does with your Google account data. Its source code is public in this repository, so everything below can be checked.

## What it uses from your Google account

- **YouTube Music.** You sign in on Google's own page inside the app. The sign-in is kept in your device's Keychain and is used only to talk to YouTube Music for you: your library, playlists, history and playback.
- **Google Drive, only if you choose "Continue with Google" in the profile sync.** BitChord asks for one permission, `drive.appdata`: a hidden folder that Google Drive sets aside for this app. It can't see, change or delete any of your other files.

## What the profile sync stores in that folder

What you need to find the app the same on your other devices: its settings, the API keys and connected accounts you entered in it (for example Spotify and Discord), your music sources, pinned and hidden items, your listening statistics (Replay), and a random key by which your own devices recognise each other when one plays for another.

## Who can read it

Only you. The data goes directly from your device to your own Google Drive and back, over an encrypted connection. It is not sent to any server of ours, and the people who make BitChord have no way to read it. It is not sold, not shared, not used for advertising, and not used to train AI models.

BitChord's use of information received from Google APIs adheres to the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements.

## Other services

Services you connect or turn on yourself (lyrics, scrobbling, Discord, Spotify, music sources, AI playlists, Listen Together) are contacted by your device to do what you asked. Your Google Drive data is not passed to them; the key or sign-in you entered for a service is used only with that service.

## Your other devices

"Play on your other devices" is off until you turn it on. While it is on, BitChord announces this device on your local network (a name and a random identifier) and looks for your others. What they say to each other, such as the songs and the volume, is encrypted and stays on that network. A television or a computer gets your music sources, with the personal keys in their addresses, only if you say so for that device or it belongs to your own BitChord profile.

## Stopping and deleting

- **Stop:** disconnect in BitChord's Settings, or remove BitChord at [myaccount.google.com/connections](https://myaccount.google.com/connections).
- **Delete the stored copy:** on [drive.google.com](https://drive.google.com), Settings → Manage apps → BitChord → Options → Delete hidden app data.
- Deleting the app removes what it kept on your device, except what iOS holds in the Keychain.

## Questions

Open an issue in this repository.

---

# BitChord per iOS: privacy

BitChord per iOS è un lettore musicale che funziona interamente sul tuo dispositivo. Questa pagina spiega cosa fa con i dati del tuo account Google. Il codice è pubblico in questo repository, quindi tutto ciò che segue si può controllare.

## Cosa usa del tuo account Google

- **YouTube Music.** Accedi dalla pagina di Google dentro l'app. L'accesso resta nel Portachiavi del dispositivo e serve solo a parlare con YouTube Music per te: libreria, playlist, cronologia e riproduzione.
- **Google Drive, solo se scegli «Continua con Google» nella sincronizzazione del profilo.** BitChord chiede un solo permesso, `drive.appdata`: una cartella nascosta che Google Drive riserva a questa app. Non può vedere, modificare o eliminare nessun altro tuo file.

## Cosa salva la sincronizzazione in quella cartella

Ciò che serve per ritrovare l'app uguale sugli altri tuoi dispositivi: le impostazioni, le chiavi API e gli account collegati che hai inserito (per esempio Spotify e Discord), le sorgenti musicali, gli elementi fissati e nascosti, le statistiche d'ascolto (Replay) e una chiave casuale con cui i tuoi dispositivi si riconoscono quando uno suona per un altro.

## Chi può leggerlo

Solo tu. I dati vanno direttamente dal tuo dispositivo al tuo Google Drive e ritorno, con una connessione cifrata. Non passano da nessun nostro server e chi realizza BitChord non ha modo di leggerli. Non vengono venduti, condivisi, usati per la pubblicità né per addestrare modelli di IA.

L'uso che BitChord fa delle informazioni ricevute dalle API di Google rispetta le [Norme sui dati utente dei servizi API di Google](https://developers.google.com/terms/api-services-user-data-policy), compresi i requisiti sull'uso limitato.

## Altri servizi

I servizi che colleghi o attivi tu (testi, scrobbling, Discord, Spotify, sorgenti musicali, playlist con IA, Ascolta insieme) vengono contattati dal tuo dispositivo per fare ciò che hai chiesto. I dati su Google Drive non vengono passati a loro; la chiave o l'accesso inserito per un servizio viene usato solo con quel servizio.

## I tuoi altri dispositivi

«Riproduci sugli altri dispositivi» è spento finché non lo attivi. Quando è attivo, BitChord annuncia questo dispositivo sulla tua rete locale (un nome e un identificativo casuale) e cerca gli altri. Ciò che si dicono, come i brani e il volume, è cifrato e resta su quella rete. Una TV o un computer riceve le tue fonti musicali, con le chiavi personali contenute nei loro indirizzi, solo se lo permetti per quel dispositivo o se fa parte del tuo stesso profilo BitChord.

## Interrompere ed eliminare

- **Interrompere:** scollega la sincronizzazione dalle Impostazioni di BitChord, oppure rimuovi BitChord da [myaccount.google.com/connections](https://myaccount.google.com/connections).
- **Eliminare la copia salvata:** su [drive.google.com](https://drive.google.com), Impostazioni → Gestisci app → BitChord → Opzioni → Elimina dati nascosti dell'app.
- Eliminando l'app sparisce ciò che teneva sul dispositivo, tranne quello che iOS conserva nel Portachiavi.

## Domande

Apri una issue in questo repository.
