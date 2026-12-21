## 1.6.2
- Video dal telefono con audio: immagine e suono ora restano a tempo. Nell'anteprima l'animazione segue l'audio: aspetta che parta (i video della galleria ci mettono un attimo a caricarsi) e ricomincia con lui a ogni giro, invece di andare per conto suo
- Anteprima dello sticker salvato: l'audio parte quando l'animazione è pronta, non più durante il caricamento
- Salvataggio ed esportazione: i fotogrammi del video che non si riescono a leggere non vengono più saltati (lo sticker risultava più corto del suo audio) e l'animazione dura esattamente quanto il pezzo di audio

## 1.6.1
- X: la ricerca dalla barra ora trova di nuovo GIF e video. Se il tuo server X non trova niente (o non risponde), l'app cerca direttamente su X con il tuo account e te lo segnala in alto
- Server X: la ricerca usa gli stessi filtri dell'app e include anche i video (va aggiornato il server)

## 1.6.0
- Emote: "Seleziona" ora mostra una barra in basso sempre visibile con "Crea pacchetto". La selezione resta mentre cambi fonte e categoria, così puoi mettere nello stesso pacchetto emote di 7TV, FFZ, GIPHY e X (la barra mostra quante ne hai prese da ciascuna). Dal menu ⋯ puoi selezionare tutte quelle visibili, deselezionare la lista attuale o svuotare tutto
- "Crea pacchetto" parte sempre da un pacchetto nuovo (nome suggerito dalla lista o dalla fonte; si può scegliere comunque un pacchetto esistente). Oltre 30 sticker vengono creati più pacchetti

## 1.5.9
- LiveContainer: "Aggiungi a WhatsApp" ora funziona anche dentro LiveContainer, che faceva risultare WhatsApp non installato. L'app prova direttamente ad aprire WhatsApp e mostra un errore solo se non ci riesce. In Impostazioni, dentro LiveContainer, la voce WhatsApp dice "Non verificabile qui"

## 1.5.8
- Sticker con audio: corretto l'errore "There was a problem importing" di WhatsApp sui pacchetti con suoni. Il file Opus dichiarava qualche millisecondo di audio in più di quello che conteneva e WhatsApp scartava tutto il pacchetto. Se un suono non viene codificato bene in Opus, ora si usa l'M4A

## 1.5.7
- Sticker con audio nei pacchetti: il suono ora è in Opus (come gli sticker con suono di WhatsApp), così dovrebbe sentirlo anche chi riceve lo sticker, non solo tu nell'anteprima. Se avevi già aggiunto il pacchetto, eliminalo da WhatsApp e aggiungilo di nuovo
- Video: vengono presi per intero (fino ai 10 secondi di WhatsApp) invece che solo i primi 3, sia nell'editor sia nelle importazioni senza editor. Puoi sempre accorciarli dall'editor

## 1.5.6
- Sticker con audio nei pacchetti: con "Aggiungi a WhatsApp" gli sticker che hanno un suono ora suonano anche su WhatsApp (WhatsApp 2.26.48.23 o successivo; le versioni vecchie li aggiungono muti). L'audio viene preparato come chiede WhatsApp (AAC mono, massimo 10 secondi)
- Suoni: nuova fonte Tuna di Voicemod (tuna.voicemod.net) accanto a MyInstants. Scegli la fonte in alto nella schermata Suoni (anche dall'editor, scheda Audio): suoni in tendenza, ricerca e altri risultati scorrendo in fondo
- X: le categorie sono quelle del tuo server: Feed (Per te), Memes (la scheda fissata) e Cronologia, ognuna con i suoi contenuti. Tolte Popolari e Nuove, che non funzionavano. Senza server resta la scheda Memes; la ricerca funziona sempre

## 1.5.5
- Sticker con audio: l'audio resta salvato con lo sticker (icona altoparlante nel pacchetto). Lo senti nell'anteprima e, tenendo premuto, crei il video per WhatsApp quando vuoi
- Editor: l'anteprima suona; i video con audio lo tengono in automatico (segue la parte di video scelta); "Sostituisci" e "Salva" mantengono l'audio
- Importazione: video da galleria, link, X e salvataggio rapido tengono il loro audio
- X: anche i video in Popolari e Nuove; nell'anteprima con pressione lunga i video hanno l'audio
- X: server facoltativo (Impostazioni → X → Server X) con foto, GIF e video di tutto il feed (Per te, scheda fissata, Cronologia): si apre subito e scorrendo in fondo carica altri contenuti. Prova prima l'indirizzo di casa, poi quello fuori casa (Tailscale)
- Scorrimento più fluido nelle griglie di emote e GIF (meno memoria per le anteprime animate)

## 1.5.4
- Sticker con audio: WhatsApp li ha lanciati. I video con audio ora durano al massimo 5 secondi e pesano molto meno (audio AAC, video leggero)
- Istruzioni aggiornate: icona sticker → Crea → scegli il video → pulsante audio → Suono originale

## 1.5.3
- Fonte X: nuova categoria con la scheda fissata nella tua Home di X (di base "Memes"), con GIF e video
- I video mostrano la durata e si vedono muti nell'anteprima con pressione lunga; toccali per farne uno sticker (anche con l'audio originale)
- Pressione lunga → "Scarica in Galleria": salva il file originale (video, GIF o immagine) in Foto
- Il nome della scheda si cambia in Impostazioni → X

## 1.5.2
- Salvataggio rapido: la GIF viene salvata per intero (fino ai 10 secondi ammessi da WhatsApp), non solo i primi 3
- Le animazioni WebP molto lunghe non vengono più tagliate
- Se una GIF è troppo pesante, il salvataggio rapido la accorcia invece di dare errore

## 1.5.1
- GIF di X: nuova ricerca per "Nuove", che poteva non mostrare risultati

## 1.5.0
- Nuova fonte X nella scheda Emote: cerca le GIF di X, guardale muoversi nella griglia e toccale per farne sticker
- Serve l'accesso a X (meglio un account secondario); puoi uscire da Impostazioni → X
- Cambiando fonte mentre una ricerca è in corso, la lista non resta più vuota

## 1.4.1
- Link di X/Twitter molto più veloci: foto, GIF e video arrivano direttamente da X, senza server cobalt
- Le GIF di X tramite cobalt non vengono più convertite sul server (prima potevano servire minuti)

## 1.4.0
- Nuova scheda Effetti nell'editor: olografico, glitter, retino bianco e nero e retino a colori
- Brillio animato: il riflesso olografico scorre e i brillantini scintillano, anche su foto fisse
- Ombra sotto lo sticker e bordo color crema (effetto carta)
- Scontorno AI migliorato: se ci sono più soggetti scegli quale tenere, pulsante per ripristinare l'originale; su iOS 16 ritaglio delle persone

## 1.3.2
- Modifica uno sticker già nel pacchetto: tienilo premuto → "Modifica nell'editor"; salvando lo sostituisci (o lo salvi come nuovo)
- Nuova scheda Audio nell'editor: suoni da MyInstants, da File (MP3, M4A, WAV, audio di un video) o l'audio originale del video
- Esporta il video con audio (con testo, disegni e bordo) per gli sticker con audio di WhatsApp

## 1.3.1
- Inquadratura automatica: il soggetto del template viene ingrandito per riempire lo sticker
- Pulsante "Inquadra soggetto" nell'editor green screen

## 1.3.0
- Green screen nella scheda Meme: oltre 7.000 template da greenscreenmemes.com e circa 300 da memes-download.com, con ricerca
- Editor green screen: il verde viene tolto in automatico, metti dietro la tua foto, GIF, video o un tuo sticker, regoli tolleranza, posizione, zoom e durata
- Esporta come sticker animato (anche trasparente, senza sfondo) oppure come video con l'audio del meme per gli sticker con audio

## 1.2.0
- Nuova sezione Suoni nella scheda Meme: suoni di MyInstants (tendenza Italia e ricerca) con ascolto
- Sticker con audio: scegli un suono e un'immagine, GIF, video o un tuo sticker e StickerLab crea il video da usare nel creatore di sticker con audio di WhatsApp

## 1.1.3
- Nuova icona dell'app: sticker con faccina su sfondo nero

## 1.1.2
- Importa backup: lo zip viene scaricato da iCloud Drive se serve, e ogni errore viene mostrato (prima alcuni fallivano in silenzio)
- Nuovo "Registro importazione" in Impostazioni: mostra ogni passaggio, utile se qualcosa non funziona

## 1.1.1
- Corretto: il pulsante "Importa backup (.zip) o .wastickers" non rispondeva al tocco

## 1.1.0
- Versioni dell'app: numero di versione e build in Impostazioni, release separata su GitHub per ogni versione
- Schermata Novità: si apre da sola dopo ogni aggiornamento (anche da Impostazioni → Novità)
- Importa backup: tocchi lo zip e parte subito (prima serviva premere "Apri")
- Ricevi dal PC: puoi trascinare anche un backup .zip per ripristinare i pacchetti
- GIPHY: GIF e sticker trasparenti nella scheda Emote (serve la chiave gratuita)

## 1.0.0
- Pacchetti di sticker per WhatsApp con controllo e riparazione automatica prima dell'invio
- Importazione da galleria, file, link (Pinterest, 7TV, FrankerFaceZ, siti), Condividi da altre app e dal PC via Wi-Fi
- Emote 7TV e FrankerFaceZ con categorie, anteprime animate e salvataggio rapido con pressione lunga
- Meme di Imgflip con testo sopra/sotto
- Editor: testi trascinabili con font da meme, disegno, bordo sticker, rimozione sfondo, taglio di GIF e video
- Server cobalt opzionale per Instagram, TikTok, X, Reddit
- Backup .zip e .wastickers, tema scuro con stile Liquid Glass
