import Foundation

/// The Italian universities whose Moodle BeepBar can connect to, besides Polimi and Padova, which
/// have their own rules in `MoodleSite`.
///
/// A site belongs here only if its public configuration (`tool_mobile_get_public_config`, answered
/// without an account) has both web services and the mobile service on: sign-in gets its token from
/// the mobile service, so a Moodle without it cannot work however the app is written. That excludes,
/// for now, Bologna's Virtuale and Milan's MyAriel among others.
///
/// - `id` is stored in the settings, the credential's key and the sync database: never rename or
///   reuse one. Remove a site only when its host is gone for good.
/// - The address is the site's own `wwwroot`, character for character: `validateToken` refuses a
///   site that calls itself something else.
/// - Some universities open a new Moodle every year. Each year is its own site with the year in its
///   id, never a moving "current" address: course ids start again on the new one, and the same ids
///   under one site would mix two years' files.
///
/// `swift scripts/checks/check-moodle-sites.swift` asks every site and reports what changed.
enum MoodleSiteCatalog {
    struct Entry: Sendable {
        let university: MoodleUniversity
        let sites: [MoodleSite]

        /// A university with one Moodle: the site has the university's id and name.
        init(_ id: String, _ name: String, _ address: StaticString) {
            university = MoodleUniversity(id: id, displayName: name)
            sites = [MoodleSite(id: id, university: university, areaName: nil, baseURL: URL(string: "\(address)")!)]
        }

        /// A university with several, or one that covers only part of it: the area says which.
        init(_ id: String, _ name: String, areas: [(id: String, name: String, address: StaticString)]) {
            let university = MoodleUniversity(id: id, displayName: name)
            self.university = university
            sites = areas.map { MoodleSite(id: "\(id)-\($0.id)", university: university, areaName: $0.name, baseURL: URL(string: "\($0.address)")!) }
        }
    }

    static let entries: [Entry] = [
        Entry("unibz", "Libera Università di Bolzano", "https://ole.unibz.it"),
        Entry("poliba", "Politecnico di Bari", "https://e-learning.poliba.it"),
        Entry("polito", "Politecnico di Torino", "https://moodle.polito.it"),
        Entry("uniroma1", "Sapienza Università di Roma", "https://elearning.uniroma1.it"),
        Entry("unitelma", "UnitelmaSapienza", "https://learn.unitelmasapienza.it"),
        Entry("unive", "Università Ca' Foscari Venezia", "https://moodle.unive.it"),
        Entry("unicampus", "Università Campus Bio-Medico di Roma", "https://elearning.unicampus.it"),
        Entry("unifortunato", "Università Giustino Fortunato", areas: [
            ("elearning", "Unifortunato eLearning", "https://elearning.unifortunato.eu"),
            ("learning", "Unifortunato Learning", "https://learning.unifortunato.eu"),
            ("campus", "Unifortunato Campus", "https://campus.unifortunato.eu"),
        ]),
        Entry("iuav", "Università Iuav di Venezia", "https://moodle.iuav.it"),
        Entry("unirc", "Università Mediterranea di Reggio Calabria", "https://e-learning.unirc.it"),
        Entry("univpm", "Università Politecnica delle Marche", "https://learn.univpm.it"),
        Entry("uniroma3", "Università Roma Tre", areas: [
            ("architettura", "Architettura", "https://architettura.el.uniroma3.it"),
            ("filcospe", "Filosofia, Comunicazione e Spettacolo", "https://filosofiacomunicazionespettacolo.el.uniroma3.it"),
            ("giurisprudenza", "Giurisprudenza", "https://giurisprudenza.el.uniroma3.it"),
            ("ing-civile", "Ingegneria Civile, Informatica e Aeronautica", "https://ingegneriacivileinformaticatecnologieaeronautiche.el.uniroma3.it"),
            ("ing-industriale", "Ingegneria Industriale, Elettronica e Meccanica", "https://ingegneriaindustrialeelettronicameccanica.el.uniroma3.it"),
            ("matfis", "Matematica e Fisica", "https://matematicafisica.el.uniroma3.it"),
            ("scienze", "Scienze", "https://scienze.el.uniroma3.it"),
            ("umanistici", "Studi Umanistici", "https://studiumanistici.el.uniroma3.it"),
            ("formonline", "Formonline", "https://formonline.uniroma3.it"),
        ]),
        Entry("uniroma5", "Università San Raffaele Roma", areas: [
            ("formazione", "Master e perfezionamento", "https://formazione.uniroma5.it"),
        ]),
        Entry("unimol", "Università del Molise", "https://www.e-learning.unimol.it"),
        Entry("uniupo", "Università del Piemonte Orientale", "https://www.dir.uniupo.it"),
        Entry("unisalento", "Università del Salento", "https://elearning.unisalento.it"),
        Entry("unisannio", "Università del Sannio", "https://handy.unisannio.it"),
        Entry("univaq", "Università dell'Aquila", "https://moodle.univaq.it"),
        Entry("uninsubria", "Università dell'Insubria", "https://elearning.uninsubria.it"),
        Entry("unibas", "Università della Basilicata", "https://learning.unibas.it/moodle"),
        Entry("unical", "Università della Calabria", "https://elearning.unical.it"),
        Entry("unitus", "Università della Tuscia", "https://moodle.unitus.it/moodle"),
        Entry("uniba", "Università di Bari Aldo Moro", "https://elearning.uniba.it"),
        Entry("unibg", "Università di Bergamo", "https://elearning15.unibg.it"),
        Entry("unibs", "Università di Brescia", "https://elearning.unibs.it"),
        Entry("unica", "Università di Cagliari", "https://elearning.unica.it"),
        Entry("unicam", "Università di Camerino", "https://learn.unicam.it"),
        Entry("unict", "Università di Catania", "https://elearning.unict.it"),
        Entry("unich", "Università di Chieti-Pescara", areas: [
            ("fad", "G@SL, supporto alla didattica", "https://fad.unich.it"),
        ]),
        Entry("unife", "Università di Ferrara", "https://elearning.unife.it"),
        Entry("unifi", "Università di Firenze", "https://e-l.unifi.it"),
        Entry("unifg", "Università di Foggia", "https://elearning.unifg.it"),
        Entry("unige", "Università di Genova", areas: [
            ("2026", "AulaWeb 2026/27", "https://2026.aulaweb.unige.it"),
            ("2025", "AulaWeb 2025/26", "https://2025.aulaweb.unige.it"),
            ("2024", "AulaWeb 2024/25", "https://2024.aulaweb.unige.it"),
        ]),
        Entry("unime", "Università di Messina", "https://elearning.unime.it"),
        Entry("unimib", "Università di Milano-Bicocca", "https://elearning.unimib.it"),
        Entry("unimore", "Università di Modena e Reggio Emilia", "https://moodle.unimore.it"),
        Entry("unior", "Università di Napoli L'Orientale", "https://elearning.unior.it"),
        Entry("uniparthenope", "Università di Napoli Parthenope", "https://elearning.uniparthenope.it"),
        Entry("unipa", "Università di Palermo", "https://elearning.unipa.it"),
        Entry("unipr", "Università di Parma", areas: [
            ("2026", "Elly 2026 Didattica", "https://elly2026.didattica.unipr.it"),
            ("2025", "Elly 2025 Didattica", "https://elly2025.didattica.unipr.it"),
            ("2026-formazione", "Elly 2026 Formazione", "https://elly2026.formazione.unipr.it"),
            ("2025-formazione", "Elly 2025 Formazione", "https://elly2025.formazione.unipr.it"),
        ]),
        Entry("unipv", "Università di Pavia", "https://elearning.unipv.it"),
        Entry("unipg", "Università di Perugia", "https://unistudium.unipg.it/unistudium"),
        Entry("unipi", "Università di Pisa", areas: [
            ("informatica", "Informatica", "https://elearning.di.unipi.it"),
            ("ingegneria", "Ingegneria", "https://elearn.ing.unipi.it"),
            ("matematica", "Matematica", "https://elearning.dm.unipi.it"),
            ("fisica", "Fisica", "https://elearning.df.unipi.it"),
            ("scienze", "Biologia, Chimica e Scienze della Terra", "https://polo3.elearning.unipi.it"),
            ("cli", "Centro Linguistico", "https://elearning.cli.unipi.it"),
            ("formazione", "Portale per la formazione", "https://formazione.elearning.unipi.it"),
            ("pf60", "Formazione insegnanti (PF60/30)", "https://pf60.elearning.unipi.it"),
            ("edvance", "Edvance", "https://edvance.elearning.unipi.it"),
        ]),
        Entry("uniroma4", "Università di Roma Foro Italico", "https://learnroma4.cineca.it"),
        Entry("unisa", "Università di Salerno", "https://elearning.new.unisa.it"),
        Entry("uniss", "Università di Sassari", "https://elearning.uniss.it"),
        Entry("unisg", "Università di Scienze Gastronomiche", "https://e-learning.unisg.it"),
        Entry("unisi", "Università di Siena", "https://elearning.unisi.it"),
        Entry("unito", "Università di Torino", areas: [
            ("samev", "Agraria e Medicina Veterinaria", "https://elearning.unito.it/samev"),
            ("biologia", "Biologia", "https://biologia.i-learn.unito.it"),
            ("cmb", "Biologia cellulare e molecolare", "https://cmb.i-learn.unito.it"),
            ("biotec", "Biotecnologie", "https://biotec.i-learn.unito.it"),
            ("chimica", "Chimica", "https://chimica.i-learn.unito.it"),
            ("competenze", "Competenze trasversali", "https://elearning.unito.it/competenzetrasversali"),
            ("dottorato", "Dottorato", "https://elearning.unito.it/dottorato"),
            ("giurisprudenza", "Giurisprudenza, insegnamenti online", "https://giurisprudenza.i-learn.unito.it"),
            ("informatica", "Informatica", "https://informatica.i-learn.unito.it"),
            ("lingue", "Lingue e Letterature Straniere", "https://elearning.unito.it/lingue"),
            ("sme", "Management ed Economia", "https://elearning.unito.it/sme"),
            ("matematica", "Matematica", "https://math.i-learn.unito.it"),
            ("medicina", "Medicina", "https://elearning.unito.it/medicina"),
            ("psicologia", "Psicologia", "https://elearning.unito.it/psych"),
            ("dstf", "Scienza e Tecnologia del Farmaco", "https://elearning.unito.it/dstf"),
            ("natura", "Scienze della Natura", "https://elearning.unito.it/scienzedellanatura"),
            ("cle", "Scienze Giuridiche, Politiche ed Economico-Sociali", "https://elearning.unito.it/scuolacle"),
            ("naturali", "Scienze Naturali", "https://naturali.i-learn.unito.it"),
            ("umanistiche", "Scienze Umanistiche", "https://elearning.unito.it/scienzeumanistiche"),
            ("diter", "Scienze, Progetto e Politiche del Territorio", "https://elearning.unito.it/diter"),
            ("specializzazione", "Scuole di specializzazione", "https://elearning.unito.it/scuole_specializzazione"),
            ("strutture", "Strutture universitarie", "https://elearning.unito.it/strutture_universitarie"),
            ("start", "Start@UniTo", "https://start.unito.it"),
        ]),
        Entry("unitn", "Università di Trento", "https://didatticaonline.unitn.it/dol"),
        Entry("units", "Università di Trieste", "https://moodle2.units.it"),
        Entry("uniud", "Università di Udine", "https://elearning.uniud.it/moodle"),
        Entry("uniurb", "Università di Urbino Carlo Bo", areas: [
            ("elearning", "E-learning UniUrb", "https://elearning.uniurb.it/moodle"),
            ("blended", "Blended learning UniUrb", "https://blended.uniurb.it/moodle"),
        ]),
        Entry("univr", "Università di Verona", "https://moodledidattica.univr.it"),
        Entry("unistrasi", "Università per Stranieri di Siena", "https://elearning.unistrasi.it"),
    ]
}
