# SteFi 1.0.8 koodiülevaatus

Vaadatud muudatused a47a8be..c562286. Xcode käivitas testikomplekti 16.12.2026. 53 testi läbisid kontrolli, 3 jäeti vahele. Allolevad leiud põhinevad koodi lugemisel. Võistlusolukordi ei reprodutseeritud.

## Kõrge risk – katkestamine võib kustutada teise kirjutaja faili

Sources/StereoCore/FileSafety.swift, read 93–95. Kui teine protsess asendab väljundi pärast lstat-kontrolli ja enne unlink-kutset, kustutab vigade koristus asendusfaili. Testis lisa nende toimingute vahele sünkroonimispunkt ja asenda fail pärast kontrolli. Asendusfail peab säilima. Kasuta aatomilist identiteedipõhist kustutamist seal, kus see on toetatud. Kui turvalist kustutamist ei saa tagada, jäta osaline fail alles ja teavita kasutajat.

## Kõrge risk – edukas kopeerimine võib kaotada kontrollitud tulemuse

Sources/StereoCore/FileSafety.swift, read 135–141 ja Engine.swift, rida 147. SHA-256 kontroll loeb avatud failideskriptorit. Kui teine protsess kopeerimise ajal väljundi ümber nimetab või eemaldab, võib kontroll ikkagi õnnestuda. Mootor kustutab seejärel ajutise koopia ja teatab edust. Testis asenda väljund esimese kirjutamise ajal PublicationOperations.write kaudu. Enne edu kinnitamist kontrolli tee ja avatud faili identiteeti ning erinevuse korral tagasta viga, et mootor säilitaks kontrollitud koopia. See kontroll ei välista hilisemaid muudatusi.

## Keskmine risk – korduskatse võib eirata varasemat viga

Sources/StereoCore/ProcessRunner.swift piirab stderr-i viimase 512 KiB-ga. TimestampRepairPolicy.shouldRetry otsib välistavaid vigu ainult sellest osast. Testi sisendiga, mille alguses on I/O viga, seejärel üle 512 KiB logi ja lõpus video DTS-i viga. Korduskatse tuleks välistada. Kogu esimese katse veatunnuseid jooksvalt onErrorLine kaudu ja säilita piiratud logi kasutajale kuvamiseks.
