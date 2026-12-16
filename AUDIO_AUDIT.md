# SteFi helitöötluse audit

16.12.2026 · 47f64a9 · FFmpeg 9.1 · macOS arm64

## Esmane ühilduvusprobleem – Dolby mono jääb alles

Kasutaja Infuse’i seadistuses ei mängi Dolby heli ilma lisatasuta. Teleri küljes on stereokõlarid. Praegune AudioPolicy.needsCleanup jätab üksiku monoraja alati töötlemata. AudioPolicy.canCopy lubab ka AC-3 ja E-AC-3 mono kopeerida ning validaator aktsepteerib seda. Mitme raja puhul võib selline mono saada ainsaks väljundrajaks. Seda käitumist kinnitavad olemasolevad monotestid.

Soovitus. Kontrolli välistatud koodekit enne kanalite arvu nii skannimisel, valikul kui ka väljundi kontrollis. Teisenda ka Dolby mono AAC-ks. Sobiv mono võib jääda muutmata. Kontrolli eraldi üksikut AC-3 ja E-AC-3 monorada ning mitme rajaga filmi, kus Dolby põhihelile lisandub stereo-kommentaar. Eesmärk on säilitada filmi põhiheli. Infuse’i taasesitust teleris pole testitud.

## 1. Kõrge risk – poolik väljund võib läbida kontrolli

CleanupEngine.convert kontrollib kestust ainult ajatemplite korduskatse järel. CleanupEngine.probe ei käsitle eduka väljumisega kaasnevaid veateateid tõrkena. Tavakatsel ei piisa FFmpegi võtme `-xerror` kasutamisest.

Katse kordamiseks loo allpool kirjeldatud MKV, jäta alles esimene pool baitidest ning käivita CleanupEngine.arguments tavakäsuga teisendus. FFmpeg kirjutas „File ended prematurely” ja väljus koodiga 0. ffprobe näitas sisendi kestuseks 5,000 s ning väljundiks 2,459 s. Mõlema faili loetava video räsi algus oli sama. Koodekid, kanalid, sagedus ja voogude arv vastasid validaatori nõuetele. Avaldamise võimalus on järeldus koodist, katses käivitati FFmpeg otse.

Soovitus. Tuvasta enneaegne lõpp jooksvalt mõlemal katsel ja keela sel juhul ka korduskatse. Lisa päris katkise MKV test, mis kontrollib lõppfaili puudumist. Võrdle säilitatavate voogude ajavahemikke. Eemaldatava pikema heliraja tõttu võib konteineri kestus õiguspäraselt lüheneda.

## 2. Keskmine risk – stereoheli võib ületada täisskaala

FFmpeg teeb kanalite segamise automaatselt. Katsetasin ühe sekundi pikkust 48 kHz 5.1 signaali, kõigis kuues kanalis sama faasiga 440 Hz siinus amplituudiga 0,5. AAC 320k, kaks kanalit, 48 kHz ja Matroska. Dekodeerimisel f32le kujule oli absoluutne tipp 1,215 ning 37,84% väärtustest ületas absoluutväärtuselt 1. Täisskaalani piirav taasesitus võib moonutada heli. See on äärmuskatse, mitte hinnang tavapärase filmi helile.

Soovitus. Võrdle normaliseeritud segamist ja tipupiirajat ka dialoogi ning dünaamilise materjaliga. Mõõda pärast AAC dekodeerimist uuesti tippe ja kontrolli ajastust. Kopeeritavaid radu pole vaja töödelda.

## 3. Heliraja valik vastab reeglitele, kuid võib eelistada kommentaari

AudioPolicy.preferred eelistab kopeeritavat stereot, seejärel monot, siis ülejäänuid. Esimeses kahes rühmas otsustavad vaikimisi märge ja voo indeks. Viimases rühmas arvestatakse pärast vaikimisi märget ka kanalite arvu ja diskreetimissagedust. Seega võib stereo-kommentaar edestada vaikimisi 5.1 põhiheli. Keele ja pealkirja põhjal ei järjestata. Probe loeb disposition-väljadest ainult vaikimisi märget. Hoiatus tekib teise vaikimisi raja korral. Automaatse eelistuse muutmine vajab tooteotsust.

FFmpeg saab valitud voo absoluutse indeksi. Video, subtiitrid, andmed ja manused kaardistatakse liigiti ning kopeeritakse. Peatükid ja üldmetaandmed võetakse sisendist. 320 kb/s on AAC sihtkiirus. Validaator kontrollib diskreetimissagedust, kanalite arvu ja koodekit, kuid ei mõõda helikvaliteeti.

## Kontrollkatse ja piirangud

Tekitasin MKV testvideoga testsrc2 128×96, 24 kaadrit sekundis, 5 s, libx265, yuv420p10le, BT.2020, PQ ja max-cll=1000,400. FLAC 5.1 algas 250 ms hiljem, kestis 4 s ning sisaldas ainult keskkanalis 440 Hz siinust amplituudiga 0,5. Kasutasin rakenduse tavakatse argumente.

- HEVC pakettide SHA-256 kuvatud esimesed 16 märki kattusid (76292356908ed41b). PQ ja BT.2020 tähised säilisid. MaxCLL-i ja Dolby Visioni RPU säilimist ei kontrollitud.
- Video algas mõlemal juhul 0 ms ja heli 250 ms juures. AAC väljund oli 48 kHz stereo. Keskkanali toon jõudis võrdselt mõlemasse kanalisse, tipp kummaski 0,355. See ei tõenda pika filmi sünkrooni.
- Tavateel võrreldakse video ja subtiitrite koodekeid ning arvu. Täielikku voogude räsi kontrollitakse rakenduses ainult ajatempli paranduse järel. Olemasolev integratsioonitest kontrollib eraldi valitud AAC ja esimese subtiitriraja paketiräsi.
- Xcode’i 58 testist läbis 55, ebaõnnestus 0. Vahele jäid kaks SMB testi ja välise ajatempliveaga faili test. Dolby Visioni näidis puudus projektis.
