# Punktduell V0.9 · iApp Studios Switzerland

Eigenständiges SwiftUI-Spiel für iPhone und iPad ab iOS/iPadOS 17. Keine Fremdbibliothek, kein Konto, kein Server. Burro und Prisma Bloom bleiben unverändert.

## App-Icon
Die rote und blaue Aqua-Kugel mit dem goldenen Bonusstern ist als 1024 × 1024 PNG eingebaut. Die bearbeitbare Vektorvorlage liegt im Verzeichnis `Design`. V0.8 und V0.9 können miteinander spielen.

## Starten
1. ZIP entpacken und `Punktduell.xcodeproj` öffnen.
2. In Xcode Scheme **Punktduell** und iPhone- oder iPad-Simulator wählen und **⌘R** drücken.
3. **Gegen den Computer** startet die Solo-Kampagne. Du bist Rot und tippst auf Dunkelblau.

## 30 Traumwelten, Aqua-Glas und 50%-Ziel
- Jedes Level dauert **60 Sekunden**. Danach geht es bei erreichtem Ziel mit einer kurzen Überblendung zur nächsten hochauflösenden Kulisse; die zählt nicht zur Spielzeit.
- Die runden Ziele haben spiegelnde Aqua-Oberflächen und klare Symbole. Ein gegnerischer Punkt zählt **+1**, ein Bonusstern **+20**, eine schwarze Falle **−1**. Eigene Punkte bleiben stehen und zählen nicht.
- Als mögliche Punkte gelten alle tatsächlich erschienenen gegnerischen Ziele (je 1) und Bonussterne (je 20). Sie zählen auch, wenn sie verpasst oder vom Gegner eingesammelt werden. Eigene und schwarze Punkte zählen nicht zum Maximum. Dein Nettoergebnis muss am Schluss mindestens die Hälfte erreichen. Bei einer ungeraden Zahl wird aufgerundet (z.B. 21 mögliche Punkte → mindestens 11).
- Die Anzeige zeigt, wie viel du bisher im Level geholt hast. Das mögliche Total wächst, solange neue Ziele auftauchen. Im Solo-Modus musst **du** die Hürde schaffen; im WLAN-Duell reicht es, wenn **mindestens einer** sie erreicht.
- Bei verfehltem Ziel lässt sich das Level wiederholen. Punkte aus vorigen Levels bleiben, die Punkte des gescheiterten Versuchs werden beim Neustart zurückgesetzt.
- Die 30 Level werden schneller und dichter. Die Sternschnuppe und der Glückskäfer sind gelegentliche Dekoration, keine Trefferziele. Fische in Level 5 und 7 bleiben ebenfalls dekorativ. Der Diebessack erscheint ab Level 3; das Sternenmonster in Level 4 und 8.

## Duell auf zwei iPhones
1. Bei Bedarf in Xcode unter **Signing & Capabilities** dein Apple-Entwicklerteam auswählen, Entwicklermodus aktivieren und **V0.8 oder V0.9** auf beide Geräte installieren.
2. Beide ins gleiche WLAN. Auf iPhone 1 **Duell auf zwei iPhones**, auf iPhone 2 **Mit Raumcode beitreten**. Beim ersten Mal Zugriff aufs lokale Netzwerk erlauben.
3. Rot (Gastgeber) startet und wiederholt das Level für beide. Beide sehen dieselben Ziele und können pausieren. Kein Online-Matchmaking. V0.7 und älter verwenden andere Spielregeln und können nicht beitreten.

## Ton und Rangliste
Das Lautsprecher-Symbol schaltet die bestehenden Effekte ein oder aus. Abgeschlossene 30-Level-Partien kommen in eine neue lokale Top-10 pro Modus. Die älteren Ranglisten werden nicht überschrieben.

## Regeltests
`swiftc Punktduell/Match.swift Tests/MatchChecks.swift -o /tmp/punktduell-checks && /tmp/punktduell-checks`
