# osTicket per Omarchy

[English guide](README.md)

Un widget per la barra di [Omarchy](https://omarchy.org) che fa da interfaccia al
pannello operatori di [osTicket](https://osticket.com): conta i ticket aperti
nella barra e permette il lavoro di tutti i giorni senza aprire il sito.

![Elenco dei ticket](docs/list.png)
![Un ticket](docs/ticket.png)

## Cosa fa

- Conta i ticket nella barra, mostra tutte le code che vedi sul sito e cerca per
  numero, email o parole.
- Mostra messaggi, note, immagini e allegati. Un clic apre l'allegato; la freccia
  accanto lo salva in Scaricati.
- Risponde e aggiunge note interne, con file, immagini incollate dagli appunti e
  risposte predefinite.
- Crea ticket e ne cambia lo stato.
- Assegna, rilascia, trasferisce, segnala ad altri, segna come risposto o scaduto,
  cambia utente, aggiunge in Cc, modifica priorità, SLA, scadenza, fonte e
  categoria, elimina e scarica il PDF. Propone solo ciò che il tuo ruolo permette.

Non c'è ancora: unire o collegare ticket, attività (task), azioni su più ticket
insieme. Per queste c'è il pulsante "Apri nel browser".

## Installazione

```bash
omarchy plugin add https://github.com/piermark/omarchy-osticket.git --enable
```

Servono Omarchy con la barra Quickshell, `python3`, `wl-paste`, `xdg-open` e
LibreOffice per aprire i documenti.

## Collegarlo al tuo osTicket

1. Clicca l'icona del ticket nella barra.
2. La prima volta chiede l'**indirizzo**: scrivi quello che usi nel browser, per
   esempio `https://ticket.example.org`, con o senza `/scp`. Deve essere https. Il
   plugin controlla che risponda una pagina di accesso osTicket, poi lo salva.
3. Entra con **utente e password** da operatore, poi con il **codice 2FA** se lo usi.

Per cambiarlo: **Cambia server** sotto i campi di accesso, oppure modifica
`~/.config/omarchy/osticket-bar.env`:

```bash
OSTICKET_URL="https://ticket.example.org"
# Facoltativo: nome utente già compilato
OSTICKET_USER=""
# Facoltativo: nome della coda contata nella barra (di norma la prima)
OSTICKET_COUNTER=""
```

## Tasti

| Tasto | Cosa fa |
|---|---|
| Su / Giù, Invio | sceglie e apre un ticket |
| Ctrl+Invio | invia la risposta: una volta prepara, la seconda conferma |
| Esc | indietro, poi chiude |

## Da sapere

- L'API di osTicket sa solo creare ticket, quindi il plugin accede come un browser
  e legge le pagine degli operatori. Non serve cambiare nulla sul server. È provato
  con osTicket **1.18.1**; altre versioni possono richiedere modifiche.
- Il codice non viene mai salvato, e la password non viene salvata a meno che tu
  non spunti **Ricorda utente e password** quando accedi.
- Il cookie di sessione resta in ~~/.local/state/omarchy/osticket-bar-session~~,
  leggibile solo da te, così un riavvio della barra o del computer non chiede di
  nuovo l'accesso finché osTicket accetta la sessione. Quando osTicket la chiude,
  accedi di nuovo. Gli allegati che apri restano in `$XDG_RUNTIME_DIR`.
- Se una richiesta aspetta più di 4 minuti che finisca un'altra richiesta a
  osTicket, si ferma con un messaggio invece di aspettare per sempre. Un programma
  di supporto che non termina mai viene fermato dopo 8 minuti.

## Accesso ricordato

Spunta **Ricorda utente e password** nella schermata di accesso per salvarli.
Vanno nel portachiavi di sistema tramite ~~secret-tool~~ (pacchetto ~~libsecret~~). Se
nessun portachiavi risponde, vanno in
~~/.config/omarchy/osticket-bar-credentials~~, leggibile solo da te (~~0600~~), e il
pannello te lo dice.

Quando la sessione salvata non c'è più, il plugin accede con utente e password
salvati. Se osTicket chiede il codice del secondo fattore, continua a chiedertelo:
il codice non viene mai salvato e il secondo fattore non viene mai saltato. Se
osTicket rifiuta la password salvata, l'accesso salvato viene cancellato.

**Esci** chiude la sessione e non rientra con l'accesso salvato finché non accedi
tu. **Dimentica l'accesso salvato**, nella schermata di accesso e nella riga in
alto del pannello, cancella utente, password e sessione salvati.
- Il contatore si aggiorna ogni 5 minuti e così **tiene viva la sessione**. Per
  chiuderla usa il pulsante Esci.
- I documenti si aprono in sola lettura con LibreOffice, qualunque sia il programma
  predefinito. Programmi, pagine web e documenti con macro vengono solo salvati.
- Le immagini collegate da altri siti non vengono caricate.
- `<testo>` viene inviato come `< testo>`: osTicket altrimenti lo cancellerebbe.
- Un'immagine incollata dagli appunti viene letta a pezzi e scartata appena supera
  il limite di 64 MB degli allegati, così un'immagine enorme non riempie la memoria.
- Ogni richiesta si interrompe dopo 60 secondi in tutto, allegati e PDF dopo 180
  secondi, anche se il server continua a mandare dati molto lentamente.

## Aggiornare e rimuovere

```bash
omarchy plugin update community.osticket
omarchy plugin remove community.osticket
```

Le impostazioni restano in `~/.config/omarchy/osticket-bar.env`; cancella anche quel file se non ti servono più.

## Licenza

MIT. Progetto non affiliato a osTicket o Enhancesoft.
