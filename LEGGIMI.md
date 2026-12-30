# TessyDownloader (iOS)

App personale, senza pubblicità, per scaricare video e immagini da un link
(Instagram, TikTok, YouTube, X, Facebook, Pinterest e centinaia di altri siti).
Funziona da sola sull'iPhone: dentro c'è Python 3.14 con **yt-dlp** e **gallery-dl**.

## Installare con AltStore

1. Apri <https://github.com/xT3SSY/TessyDownloader-iOS/actions>, entra nell'ultima build verde
   e scarica **TessyDownloader-iOS-IPA** (in fondo, sezione *Artifacts*).
2. Estrai lo zip: dentro c'è `TessyDownloader.ipa`.
3. Installalo con AltStore / AltServer come TessyTV.
4. L'app sull'iPhone si chiama **TessyDL**.

Ogni `git push` su `main` crea una nuova IPA.

## Usarla

- Copia il link da Instagram/TikTok → apri TessyDL → **Incolla** (o il riquadro "C'è un link negli appunti").
- Con "Salva subito in Foto" attivo (Impostazioni ⚙️), il file finisce direttamente nel rullino.
- I file restano anche in **File › Su iPhone › TessyDL › Download**.

### Dal tasto Condividi (Comando rapido)

App Comandi → nuovo comando:
1. ⓘ → attiva **Mostra nel foglio di condivisione** (input: URL, Testo)
2. **Codifica URL** → *Input comando*
3. **Apri URL** → `tessydl://download?url=` + *URL codificato*

Da Instagram: Condividi › il tuo comando → TessyDL si apre e scarica.

## Contenuti che richiedono il login

Impostazioni ⚙️ › **Accedi a Instagram** (o TikTok, X…). Il login resta solo sull'iPhone.

Instagram viene usato **senza account**: foto, caroselli e reel pubblici non ne hanno bisogno.
Se un contenuto (es. una storia) richiede il login, l'app chiede conferma prima di usare il tuo account.
Instagram può limitare gli account usati per scaricare: meglio un account secondario.

## Se un sito smette di funzionare

Impostazioni ⚙️ › **Aggiorna yt-dlp e gallery-dl**, poi chiudi e riapri l'app.
Non serve ricompilare.

## Limiti

- Niente ffmpeg su iOS: i video con audio separato (YouTube) vengono uniti dall'app;
  qualità massima 1080p H.264.
- YouTube può non funzionare del tutto (richiede un motore JavaScript che sull'iPhone non c'è).

## Struttura

- `Sources/` – app SwiftUI; `Sources/Bridge/PyBridge.m` avvia Python
- `python/tessy_engine.py` – motore di download (yt-dlp → gallery-dl)
- `scripts/` – scaricano Python per iOS e lo inseriscono nell'app
- `.github/workflows/build_ipa.yml` – build IPA non firmata
