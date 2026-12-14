// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

/// a page in a sort scenario: `group` is the folder it belongs in, nil for a tab that stands alone
nonisolated struct SortPage: Sendable {
    let host: String
    let path: String
    let title: String
    let description: String
    let body: String
    let group: String?

    init(_ host: String, _ path: String, _ title: String, _ description: String, _ body: String, _ group: String?) {
        self.host = host
        self.path = path
        self.title = title
        self.description = description
        self.body = body
        self.group = group
    }

}

nonisolated struct SortScenario: Sendable {
    let name: String
    let pages: [SortPage]
    /// words a folder name may not contain: sites and page types
    let banned: [String]
}

nonisolated enum SortScenarios {
    static let all = [trips, shopping, project]

    static let trips = SortScenario(
        name: "trips",
        pages: [
            SortPage(
                "tripadvisor.com", "/Tourism-g187070-France-Vacations.html", "France 2026: Best Places to Visit - Tripadvisor",
                "France Tourism: Tripadvisor has 61,204,518 reviews of France Hotels, Attractions, and Restaurants making it your best France resource.",
                "Europe › France. Explore France. From the lavender fields of Provence to the cafés of Paris, plan your stay with traveller reviews and photos.",
                "france"),
            SortPage(
                "github.com", "/acme/atlas/pulls", "Pull requests · acme/atlas",
                "Contribute to acme/atlas development by creating an account on GitHub.",
                "Filters. 14 Open, 302 Closed. Fix retry backoff in sync client #918 opened 2 hours ago. Bump swift-collections #915.",
                nil),
            SortPage(
                "booking.com", "/hotel/it/artemide-rome.html", "Hotel Artemide, Rome (updated prices 2026)",
                "Set in a 19th-century building on Via Nazionale, Hotel Artemide offers a rooftop terrace, spa and free minibar, 10 minutes' walk from Termini station.",
                "Home › Italy › Lazio › Rome › Hotel Artemide. Via Nazionale 22, Central Station, 00184 Rome, Italy. Excellent location, rated 9.4. Reserve your stay.",
                "italy"),
            SortPage(
                "telegraph.com", "/travel/destinations/europe/france/nice/hotels/le-negresco-hotel/", "Le Negresco hotel review, Nice, France | Telegraph Travel",
                "Read our expert review of Le Negresco in Nice: a belle époque landmark on the Promenade des Anglais with a pink dome and a private beach.",
                "Telegraph expert rating 9 out of 10. The grande dame of the French Riviera has watched over the Baie des Anges since 1913.",
                "france"),
            SortPage(
                "tripadvisor.com", "/Tourism-g187768-Italy-Vacations.html", "Italy 2026: Best Places to Visit - Tripadvisor",
                "Italy Tourism: Tripadvisor has 98,377,120 reviews of Italy Hotels, Attractions, and Restaurants making it your best Italy resource.",
                "Europe › Italy. Explore Italy. From the canals of Venice to the hill towns of Tuscany, plan your stay with traveller reviews and photos.",
                "italy"),
            SortPage(
                "goodfood.com", "/recipes/best-ever-chocolate-brownies-recipe", "Best ever chocolate brownies recipe | Good Food",
                "A foolproof brownie recipe for a squidgy chocolate bake. Great for a bake sale, afternoon tea or simply with a cup of coffee.",
                "Prep 25 mins. Cook 35 mins. Easy. Cuts into 16 squares. Ingredients: 185g unsalted butter, 185g dark chocolate, 85g plain flour, 3 large eggs.",
                nil),
            SortPage(
                "booking.com", "/hotel/fr/jeanne-d-arc-le-marais.html", "Hôtel Jeanne d'Arc Le Marais, Paris (updated prices 2026)",
                "Located 600 m from Place des Vosges, Hôtel Jeanne d'Arc Le Marais offers soundproofed rooms with free WiFi in the 4th arrondissement.",
                "Home › France › Île-de-France › Paris › 4th arr. 3 Rue de Jarente, 75004 Paris, France. Superb location, rated 9.1. Reserve your stay.",
                "france"),
            SortPage(
                "cntraveller.com", "/review/hotel-savoy-florence", "Hotel Savoy, Florence: hotel review | Condé Nast Traveller",
                "Our review of Hotel Savoy on Piazza della Repubblica: Rocco Forte's Florentine outpost, five minutes from the Duomo and the Uffizi.",
                "Why book? For a front-row seat on Florence. The Tuscan capital is at the door and Italy's best gelato is a short stroll away.",
                "italy"),
            SortPage(
                "news.ycombinator.com", "/", "Hacker News", "",
                "1. Show HN: A terminal multiplexer in 500 lines. 2. The unreasonable effectiveness of plain text. 3. Ask HN: What are you working on?",
                nil),
            SortPage(
                "booking.com", "/hotel/fr/le-negresco.html", "Hotel Le Negresco, Nice (updated prices 2026)",
                "Facing the Mediterranean on the Promenade des Anglais, Hotel Le Negresco has a private beach, a Michelin-starred restaurant and an art collection.",
                "Home › France › Provence-Alpes-Côte d'Azur › Nice › Hotel Le Negresco. 37 Promenade des Anglais, 06000 Nice, France. Rated 9.0.",
                "france"),
            SortPage(
                "booking.com", "/hotel/it/brunelleschi-florence.html", "Brunelleschi Hotel, Florence (updated prices 2026)",
                "Housed in a Byzantine tower and a medieval church, Brunelleschi Hotel is 100 m from the Duomo and offers elegant rooms with free WiFi.",
                "Home › Italy › Tuscany › Florence › Brunelleschi Hotel. Piazza Santa Elisabetta 3, 50122 Florence, Italy. Exceptional location, rated 9.3.",
                "italy"),
            SortPage(
                "timeout.com", "/paris/en/hotels/best-hotels-in-paris", "The 30 best hotels in Paris, reviewed | Time Out",
                "From palace hotels to budget boutiques, our editors review the best places to stay in Paris for every pocket.",
                "Paris hotels reviewed by Time Out's local experts. Whether you want a view of the Eiffel Tower or a hideaway in the Marais, France's capital delivers.",
                "france"),
            SortPage(
                "github.com", "/acme/atlas/issues", "Issues · acme/atlas",
                "Contribute to acme/atlas development by creating an account on GitHub.",
                "Filters. 41 Open, 1,120 Closed. Crash on launch when the cache is empty #920. Settings search misses synonyms #917.",
                nil),
            SortPage(
                "telegraph.com", "/travel/destinations/europe/italy/rome/hotels/hotel-de-russie/", "Hotel de Russie review, Rome, Italy | Telegraph Travel",
                "Read our expert review of Hotel de Russie in Rome: a secret garden between the Spanish Steps and Piazza del Popolo.",
                "Telegraph expert rating 9 out of 10. One of the Eternal City's most glamorous addresses, with terraced gardens climbing the Pincio hill.",
                "italy"),
        ],
        banned: ["tripadvisor", "booking", "telegraph", "review", "hotel", "time out", "recipe"])

    static let shopping = SortScenario(
        name: "shopping",
        pages: [
            SortPage(
                "amazon.com", "/Sony-WH-1000XM6-Cancelling-Headphones/dp/B0F3PT1VBL", "Amazon.com: Sony WH-1000XM6 Wireless Noise Cancelling Headphones, Black : Electronics",
                "Buy Sony WH-1000XM6 Wireless Noise Cancelling Headphones with 30-hour battery life and free delivery on eligible orders.",
                "Sony WH-1000XM6 The Best Wireless Noise Canceling Headphones. 4.6 out of 5 stars, 3,208 ratings. $448.00. In stock. Add to Cart.",
                "headphones"),
            SortPage(
                "weather.com", "/weather/tenday/l/London", "London, England 10-Day Weather Forecast - The Weather Channel",
                "Be prepared with the most accurate 10-day forecast for London, England with highs, lows and chance of precipitation.",
                "Tonight: cloudy, low 6°. Thursday: showers, high 9°. Friday: partly cloudy, high 8°. Saturday: rain, high 10°.",
                nil),
            SortPage(
                "rtings.com", "/headphones/reviews/sony/wh-1000xm6-wireless", "Sony WH-1000XM6 Wireless Review - RTINGS.com",
                "The Sony WH-1000XM6 are premium noise cancelling over-ear headphones. They have a redesigned folding hinge and improved ANC over the XM5.",
                "Tested using methodology v1.8. Noise isolation 9.1. Travel 8.6. Our verdict: the best noise cancelling headphones we've tested.",
                "headphones"),
            SortPage(
                "bestbuy.com", "/site/bose-quietcomfort-ultra-wireless-noise-cancelling-over-the-ear-headphones-black/6554461.p", "Bose QuietComfort Ultra Wireless Noise Cancelling Over-the-Ear Headphones Black 880066-0100 - Best Buy",
                "Shop Bose QuietComfort Ultra Wireless Noise Cancelling Over-the-Ear Headphones Black at Best Buy. Find low everyday prices and buy online for pickup.",
                "Bose QuietComfort Ultra. $429.00. Pickup: ready within 1 hour. 4.7 stars, 5,912 reviews. Immersive audio, world-class noise cancellation.",
                "headphones"),
            SortPage(
                "wikipedia.com", "/wiki/Byzantine_Empire", "Byzantine Empire - Wikipedia", "",
                "The Byzantine Empire, also referred to as the Eastern Roman Empire, was the continuation of the Roman Empire centred in Constantinople during late antiquity and the Middle Ages.",
                nil),
            SortPage(
                "theverge.com", "/24190372/sony-wh-1000xm6-vs-bose-quietcomfort-ultra-comparison", "Sony WH-1000XM6 vs. Bose QuietComfort Ultra: which flagship headphones should you buy? - The Verge",
                "Sony and Bose both make excellent noise-canceling headphones. Here's how the WH-1000XM6 and the QuietComfort Ultra compare on sound, comfort and price.",
                "It's the question we get more than any other: Sony or Bose? Both pairs of headphones cost over $400, and both cancel noise brilliantly.",
                "headphones"),
            SortPage(
                "youtube.com", "/watch?v=jfKfPfyJRdk", "lofi hip hop radio 📚 beats to relax/study to - YouTube",
                "Thank you for listening, I hope you will have a good time here.",
                "Lofi Girl. 14.2M subscribers. 38,201 watching now. Started streaming on 12 Jul 2022.",
                nil),
            SortPage(
                "sony.com", "/electronics/headband-headphones/wh-1000xm6", "WH-1000XM6 Wireless Noise Cancelling Headphones | Sony UK",
                "Discover the WH-1000XM6 with industry-leading noise cancellation, studio-quality sound and crystal-clear calls.",
                "The best just got better. Twelve microphones and the new QN3 processor. Available in Black, Platinum Silver and Midnight Blue. £399.",
                "headphones"),
            SortPage(
                "monzo.com", "/accounts", "Accounts – Monzo", "",
                "Personal account. Balance £1,204.18. Pots: Rent, Holiday, Rainy day. Recent: Tesco, TfL, Pret A Manger.",
                nil),
            SortPage(
                "reddit.com", "/r/headphones/comments/1k2x9aa/xm6_or_qc_ultra_for_long_flights/", "XM6 or QC Ultra for long flights? : r/headphones",
                "I fly about twice a month and my old headphones finally died. Torn between the Sony WH-1000XM6 and the Bose QC Ultra.",
                "Posted by u/window_seat. 214 comments. Top comment: I own both. Bose is more comfortable, Sony has better battery and noise cancelling.",
                "headphones"),
        ],
        banned: ["amazon", "best buy", "rtings", "verge", "reddit", "review"])

    static let project = SortScenario(
        name: "project",
        pages: [
            SortPage(
                "github.com", "/acme/atlas/pull/482", "Checkout redesign: new payment sheet by mira · Pull Request #482 · acme/atlas",
                "Implements the new payment sheet from the checkout redesign spec. Adds Apple Pay as the first option and removes the legacy card form.",
                "mira wants to merge 14 commits into main from checkout-redesign. Review required. 3 checks passing.",
                "checkout"),
            SortPage(
                "cooking.com", "/recipes/1017089-roasted-salmon", "Roasted Salmon With Miso Rice Recipe - NYT Cooking",
                "This one-pan dinner comes together in 30 minutes. The rice steams under the salmon and soaks up the miso and ginger.",
                "Total time 30 minutes. Rating 5 stars (9,210). Ingredients: 2 cups Japanese short-grain rice, ¼ cup white miso, 4 salmon fillets.",
                nil),
            SortPage(
                "docs.google.com", "/document/d/1xQ9/edit", "Atlas Checkout Redesign – Spec - Google Docs",
                "",
                "Atlas Checkout Redesign. Owner: Mira. Status: in review. Goals: cut checkout abandonment from 31% to 24% by making the payment sheet a single step.",
                "checkout"),
            SortPage(
                "figma.com", "/design/k3Jd/Atlas-Checkout-Redesign", "Atlas Checkout Redesign – Figma",
                "Created with Figma",
                "Pages: Payment sheet, Order summary, Empty states, Handoff. 42 frames.",
                "checkout"),
            SortPage(
                "open.spotify.com", "/playlist/37i9dQZF1DX8NTLI2TtZa6", "Deep Focus | Spotify Playlist",
                "Keep calm and focus with ambient and post-rock music.",
                "Deep Focus. Spotify. 4,812,330 saves. about 12 hr. Play.",
                nil),
            SortPage(
                "linear.com", "/acme/issue/ATL-212/checkout-redesign-rollout", "ATL-212 Checkout redesign rollout",
                "",
                "ATL-212. In Progress. Assignee: Mira. Project: Atlas. Roll the new checkout out to 10% of traffic behind the payment_sheet_v2 flag.",
                "checkout"),
            SortPage(
                "reddit.com", "/r/MechanicalKeyboards/comments/1jx0p1/first_build_thoughts/", "First build, thoughts? : r/MechanicalKeyboards",
                "Finally finished my first 65% board. Gateron Oil Kings, PBT keycaps, tape mod.",
                "Posted by u/thockfan. 88 comments. Top comment: Clean build! How do the stabs sound?",
                nil),
            SortPage(
                "github.com", "/acme/atlas/issues/467", "Checkout: Apple Pay button misaligned on small screens · Issue #467 · acme/atlas",
                "On a 375pt wide screen the Apple Pay button in the new checkout payment sheet overlaps the order total.",
                "Open. mira opened this issue 3 days ago. 5 comments. Labels: bug, checkout-redesign.",
                "checkout"),
            SortPage(
                "mail.google.com", "/mail/u/0/", "Inbox (3) - Gmail", "",
                "Compose. Inbox 3. Starred. Snoozed. Sent. Drafts. Your receipt from Apple. Dentist appointment reminder. Weekly digest.",
                nil),
            SortPage(
                "notion.com", "/acme/Checkout-redesign-launch-plan-5f1c", "Checkout redesign launch plan",
                "",
                "Launch plan for the Atlas checkout redesign. Milestones: design handoff, payment sheet behind flag, 10% rollout, full rollout. Risks: Apple Pay domain verification.",
                "checkout"),
        ],
        banned: ["github", "google", "figma", "notion", "linear", "docs", "issue", "pull request"])
}

extension SortPage {
    var url: URL { URL(string: "https://\(host)\(path)")! }
    /// what a page's opening words read as once indexed
    var words: String { description + ". " + body }
}
#endif
