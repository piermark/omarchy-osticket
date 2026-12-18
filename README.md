# osTicket for Omarchy

[Guida in italiano](README.it.md)

A bar widget for [Omarchy](https://omarchy.org) that is a front end for
[osTicket](https://osticket.com)'s staff panel: the open tickets are counted in
the bar, and the panel does an agent's daily work without opening the site.

![Ticket list](docs/list.png)
![A ticket](docs/ticket.png)

## What it does

- Counts tickets in the bar, lists every queue you see on the site, and searches
  by number, e-mail or words.
- Shows a ticket's messages, notes, pictures and attachments. A click opens an
  attachment; the arrow beside it saves it to Downloads.
- Replies and adds internal notes, with files, pictures from the clipboard and
  canned responses.
- Creates tickets and changes their status.
- Assigns, releases, transfers, refers, marks as answered or overdue, changes the
  owner, adds a Cc, edits priority, SLA, due date, source and help topic, deletes
  and downloads the PDF. Only what your osTicket role allows is offered.

Not there yet: merging and linking tickets, tasks, actions on several tickets at
once. Use the "Open in browser" button for those.

## Install

```bash
omarchy plugin add https://github.com/piermark/omarchy-osticket.git --enable
```

Needs Omarchy with the Quickshell bar, `python3`, `wl-paste`, `xdg-open`, and
LibreOffice to open office documents.

## Connect it to your osTicket

1. Click the ticket icon in the bar.
2. The first time it asks for the **address**: type the one you use in the
   browser, such as `https://ticket.example.org`. With or without `/scp` is fine.
   It must be https. The plugin checks that an osTicket login page answers there,
   then saves it.
3. Log in with your agent **username and password**, then the **second factor**
   code if you have one.

To change it later, use **Change server** under the login fields, or edit
`~/.config/omarchy/osticket-bar.env`:

```bash
OSTICKET_URL="https://ticket.example.org"
# Optional: username already filled in
OSTICKET_USER=""
# Optional: name of the queue counted in the bar (default: the first one)
OSTICKET_COUNTER=""
```

## Keys

| Key | Does |
|---|---|
| Up / Down, Enter | choose and open a ticket |
| Ctrl+Enter | send the reply: once to prepare it, again to confirm |
| Esc | back, then close |

## Good to know

- osTicket's API can only create tickets, so the plugin logs in as a browser does
  and reads the staff pages. It needs no change on the server. It was tested on
  osTicket **1.18.1**; another version may need adjusting.
- The code is never stored, and the password is not stored unless you tick
  **Remember my username and password** when you log in.
- The session cookie is kept in ~~/.local/state/omarchy/osticket-bar-session~~,
  readable only by you, so a restart of the shell or of the computer does not ask
  you to log in again while osTicket still accepts the session. When osTicket ends
  it, you log in again. The attachments you open stay in `$XDG_RUNTIME_DIR`.
- If a request waits more than 4 minutes for another osTicket request to finish,
  it stops with a message instead of waiting forever. A helper that never exits is
  stopped after 8 minutes.

## Remembered login

Tick **Remember my username and password** on the login screen to save them. They
go to the system keyring through ~~secret-tool~~ (package ~~libsecret~~). If no
keyring answers, they go to ~~~/.config/omarchy/osticket-bar-credentials~~, which
only you can read (~~0600~~), and the panel tells you so.

When the saved session is gone, the plugin logs in with the saved username and
password. If osTicket asks for the second factor code, it still asks you for it:
the code is never saved, and the second factor is never skipped. If osTicket
refuses the saved password, the saved login is deleted.

**Log out** ends the session and does not log in again with the saved login until
you log in yourself. **Forget saved login**, in the login screen and in the top
row of the panel, deletes the saved username, password and session.
- The counter refreshes every 5 minutes, which **keeps the session alive**. Use
  the log out button to end it.
- Office documents open read-only in LibreOffice, whatever the default program.
  Programs, web pages and documents with macros are saved, not opened.
- Pictures linked from other sites are not loaded.
- `<text>` is sent as `< text>`: osTicket would otherwise delete it.
- A picture pasted from the clipboard is read in pieces and dropped as soon as it
  passes the 64 MB attachment limit, so a huge image cannot fill memory.
- Each request gives up after 60 seconds in total, attachments and PDFs after 180
  seconds, even if the server keeps sending data very slowly.

## Update and remove

```bash
omarchy plugin update community.osticket
omarchy plugin remove community.osticket
```

Its settings stay in `~/.config/omarchy/osticket-bar.env`; delete that file too if you want them gone.

## License

MIT. Not affiliated with osTicket or Enhancesoft.
