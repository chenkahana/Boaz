import Foundation

/// Fixed fixture data for the Recall@5 test (T10). Inline so `Package.swift` needs no test resources.
enum PageMemoryFixtures {
    struct FixturePage {
        let id: String
        let spaceID: String?
        let url: URL
        let host: String
        let title: String
        let text: String
    }

    struct FixtureQuery {
        let query: String
        let expectedID: String
    }

    static let profileID = "p1"
    static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private static func page(_ id: String, _ host: String, _ path: String, spaceID: String? = nil,
                             title: String, text: String) -> FixturePage {
        FixturePage(id: id, spaceID: spaceID, url: URL(string: "https://\(host)/\(path)")!, host: host,
                   title: title, text: text)
    }

    // MARK: Travel

    static let pages: [FixturePage] = [
        page("trv1", "google.com", "search?q=flights+to+milan", spaceID: "travel",
             title: "flights to milan - Google Search",
             text: """
             Search results for round-trip flights from New York to Milan Malpensa airport in June. Compare \
             prices across airlines including Delta, Lufthansa, and ITA Airways. Fares start around $650 \
             round trip, with the cheapest options connecting through Frankfurt or Zurich.
             """),
        page("trv2", "booking.com", "reservations/12345", spaceID: "travel",
             title: "Your Milan Hotel Reservation Is Confirmed",
             text: """
             Thank you for booking Hotel Principe di Savoia in Milan for 4 nights starting June 12. \
             Check-in time is 3 PM, check-out is 11 AM. Free cancellation is available until June 1.
             """),
        page("trv3", "hertz.com", "reservations/milan-linate", spaceID: "travel",
             title: "Rental Car Reservation - Milan Linate Airport",
             text: """
             Your compact car rental at Milan Linate Airport is confirmed for pickup on June 12 and return \
             on June 16. A valid driver's license and a credit card in the renter's name are required at pickup.
             """),
        page("trv4", "notion.so", "italy-trip-itinerary", spaceID: "travel",
             title: "Italy Trip Itinerary - Day by Day Plan",
             text: """
             Day 1: arrive in Milan, check into the hotel, and walk to the Duomo di Milano. Day 2: a day trip \
             to Lake Como. Day 3: train to Florence. Day 4: the Uffizi Gallery and dinner in the city center.
             """),
        page("trv5", "usvisa-info.com", "status/9981", spaceID: "travel",
             title: "Schengen Visa Application Status",
             text: """
             Your Schengen visa application for travel to Italy has been approved. Please collect your \
             passport from the visa center within 10 business days.
             """),
        page("trv6", "allianz-travel.com", "policy/55210", spaceID: "travel",
             title: "Travel Insurance Policy Summary",
             text: """
             Your travel insurance policy covers trip cancellation, lost luggage, and emergency medical \
             expenses for your upcoming trip to Italy from June 12 to June 20.
             """),
        page("trv7", "pinterest.com", "pin/europe-packing-list", spaceID: "travel",
             title: "Packing List for a Two Week Europe Trip",
             text: """
             Essentials for a two week trip across Italy and France: passport, a plug adapter, comfortable \
             walking shoes, a light rain jacket, and a portable phone charger.
             """),
        page("trv8", "xe.com", "currency/usd-eur", spaceID: "travel",
             title: "Currency Exchange Rates Today - USD to EUR",
             text: """
             The current exchange rate for US Dollar to Euro. Check live rates before exchanging cash for \
             your upcoming trip to Italy.
             """),
        page("trv9", "trenitalia.com", "tickets/milan-florence", spaceID: "travel",
             title: "Trenitalia - Train Tickets, Milan to Florence",
             text: """
             Your high speed train ticket from Milano Centrale to Firenze Santa Maria Novella is confirmed \
             for June 14 at 9:15 AM, seat 14C in car 5.
             """),
        page("trv10", "ynet.co.il", "weather/milano", spaceID: "travel",
             title: "מזג האוויר מחר במילאנו",
             text: """
             תחזית מזג האוויר למילאנו ליום מחר: שמשי וחם, טמפרטורות של כ-28 מעלות. מומלץ להביא כובע וקרם הגנה \
             ולשתות הרבה מים.
             """),

        // MARK: Dev

        page("dev1", "github.com", "boaz/boaz/pull/482", spaceID: "dev",
             title: "Fix sync race condition in CloudKit engine (#482)",
             text: """
             This pull request fixes a race condition in the CloudKit sync engine where pending changes \
             could be dropped when two writes raced on the same record. Added a regression test covering \
             the interleaving.
             """),
        page("dev2", "stackoverflow.com", "questions/codable-custom-keys", spaceID: "dev",
             title: "swift - How to make a struct conform to Codable with custom keys",
             text: """
             I'm trying to make my Swift struct conform to Codable, but the JSON keys use snake_case while \
             my properties use camelCase. How do I map CodingKeys correctly for this?
             """),
        page("dev3", "github.com", "groue/GRDB.swift/blob/master/Documentation/Migrations.md", spaceID: "dev",
             title: "GRDB.swift Documentation - Migrations",
             text: """
             DatabaseMigrator lets you define migrations to incrementally update your database schema. Each \
             migration runs once, in registration order, inside its own transaction.
             """),
        page("dev4", "github.com", "infra/k8s/web-service.yaml", spaceID: "dev",
             title: "kubernetes deployment config for the web service",
             text: """
             This YAML defines a Kubernetes Deployment with three replicas for the web service, including \
             resource limits and a liveness probe on port 8080.
             """),
        page("dev5", "circleci.com", "builds/4821", spaceID: "dev",
             title: "CI Build #4821 Failed - Unit Tests",
             text: """
             The unit test job failed on commit a1b2c3d with 2 failing tests in StoreMigrationTests. See \
             the log for the full stack trace and assertion failure.
             """),
        page("dev6", "github.com", "boaz/boaz/issues/510", spaceID: "dev",
             title: "Sync bug: duplicate records after reconnect",
             text: """
             After the CloudKit sync engine reconnects following a network drop, duplicate sidebar items \
             sometimes appear. Investigating whether the pending queue double enqueues on reconnect.
             """),
        page("dev7", "npmjs.com", "package/date-fns", spaceID: "dev",
             title: "npm package: date-fns",
             text: """
             date-fns is a modern JavaScript date utility library providing the most comprehensive, yet \
             simple and consistent toolset for manipulating dates in browsers and Node.js.
             """),
        page("dev8", "postgresql.org", "docs/alter-table-migration", spaceID: "dev",
             title: "PostgreSQL ALTER TABLE migration guide",
             text: """
             This guide explains how to safely add a column to a large PostgreSQL table without locking it \
             for writes, using a default value and a background backfill.
             """),
        page("dev9", "github.com", "terraform-aws-modules/terraform-aws-vpc", spaceID: "dev",
             title: "terraform-aws-vpc module README",
             text: """
             Terraform module which creates VPC resources on AWS, including public and private subnets, \
             NAT gateways, and route tables.
             """),
        page("dev10", "marketplace.visualstudio.com", "items?itemName=swift-testing", spaceID: "dev",
             title: "Swift Testing extension - Visual Studio Code Marketplace",
             text: """
             This extension adds syntax highlighting and test discovery for the Swift Testing framework \
             inside Visual Studio Code.
             """),

        // MARK: News

        page("news1", "nytimes.com", "2026/11/tech-ai-chip", spaceID: "news",
             title: "Tech giant unveils new AI chip at conference",
             text: """
             The company announced a new generation of AI accelerator chips promising twice the performance \
             per watt of the previous generation, aimed at data center customers.
             """),
        page("news2", "local-news.com", "city-council-bike-lanes", spaceID: "news",
             title: "City council approves new bike lane network",
             text: """
             The city council voted 7-2 to approve a new network of protected bike lanes downtown, with \
             construction expected to begin next spring.
             """),
        page("news3", "bbc.com", "world/earthquake-coast", spaceID: "news",
             title: "Earthquake strikes off the coast, no major damage reported",
             text: """
             A magnitude 5.8 earthquake struck off the coast early this morning. Authorities report no \
             major damage or injuries, though some residents felt strong shaking.
             """),
        page("news4", "espn.com", "recap/championship-overtime", spaceID: "news",
             title: "Home team wins championship in overtime thriller",
             text: """
             The home team clinched the championship with a dramatic overtime goal, capping off a \
             remarkable playoff run in front of a sold out crowd.
             """),
        page("news5", "weather.com", "forecast/weekend", spaceID: "news",
             title: "Weekend weather: sunny skies expected across the region",
             text: """
             Forecasters expect clear skies and mild temperatures this weekend, a welcome break after a \
             stretch of rain earlier in the week.
             """),
        page("news6", "bloomberg.com", "markets/close-higher-earnings", spaceID: "news",
             title: "Stock market closes higher on strong earnings",
             text: """
             Major indexes closed higher Tuesday as several large companies reported quarterly earnings \
             that beat analyst expectations.
             """),
        page("news7", "politico.com", "congress/infrastructure-bill", spaceID: "news",
             title: "Lawmakers debate new infrastructure spending bill",
             text: """
             Lawmakers spent the day debating a proposed infrastructure spending bill that would fund \
             repairs to roads, bridges and public transit systems.
             """),
        page("news8", "space.com", "news/new-exoplanet-habitable-zone", spaceID: "news",
             title: "Researchers discover new exoplanet in habitable zone",
             text: """
             Astronomers announced the discovery of a new exoplanet orbiting within the habitable zone of \
             its star, raising hopes it could harbor liquid water.
             """),
        page("news9", "reuters.com", "climate/sea-level-report", spaceID: "news",
             title: "Report warns of rising sea levels threatening coastal cities",
             text: """
             A new climate report warns that rising sea levels could threaten dozens of coastal cities \
             within the next fifty years without significant mitigation.
             """),
        page("news10", "variety.com", "awards/season-kickoff", spaceID: "news",
             title: "Award season kicks off with surprise nominations",
             text: """
             This year's award season kicked off with several surprise nominations, shaking up predictions \
             for the ceremony next month.
             """),

        // MARK: Shopping

        page("shop1", "amazon.com", "dp/headphones", spaceID: "shopping",
             title: "Wireless Noise Cancelling Headphones - Product Page",
             text: """
             These over-ear wireless headphones feature active noise cancellation, 30 hour battery life, \
             and a comfortable memory foam headband. Currently on sale.
             """),
        page("shop2", "amazon.com", "orders/9981", spaceID: "shopping",
             title: "Your Amazon Order Has Shipped",
             text: """
             Your order of a wireless keyboard and mouse combo has shipped and is expected to arrive by \
             Thursday. Track your package for live updates.
             """),
        page("shop3", "instacart.com", "orders/weekly-groceries", spaceID: "shopping",
             title: "Weekly Grocery Delivery - Order Summary",
             text: """
             Your grocery delivery is scheduled for tomorrow between 2 and 4 PM, including fresh produce, \
             milk, eggs and bread.
             """),
        page("shop4", "runnersworld.com", "gear/best-running-shoes", spaceID: "shopping",
             title: "Best Running Shoes of the Year - Review",
             text: """
             We tested a dozen pairs of running shoes this year; this pick stood out for its cushioning, \
             breathability and durable outsole on long runs.
             """),
        page("shop5", "bestbuy.com", "deals/laptop-flash-sale", spaceID: "shopping",
             title: "Flash Sale: 40% Off Laptops This Weekend",
             text: """
             Save up to 40% on select laptops this weekend only, including gaming laptops, ultrabooks and \
             2-in-1 convertibles while supplies last.
             """),
        page("shop6", "wayfair.com", "furniture/dining-table", spaceID: "shopping",
             title: "Mid Century Modern Dining Table - Furniture Store",
             text: """
             This solid wood dining table seats six and features clean mid century modern lines, available \
             in walnut or oak finish.
             """),
        page("shop7", "foodnetwork.com", "recipes/lentils-spinach", spaceID: "shopping",
             title: "A Simple Recipe with Lentils and Spinach",
             text: """
             This comforting recipe combines red lentils, spinach and warm spices for a hearty weeknight \
             dinner that comes together in under 30 minutes. Serve with rice or flatbread.
             """),
        page("shop8", "zara.com", "size-guide/jackets", spaceID: "shopping",
             title: "Men's Jacket Size Guide",
             text: """
             Use this size guide to find your perfect fit for our jackets, including chest, waist and \
             sleeve length measurements in both US and EU sizing.
             """),
        page("shop9", "chewy.com", "subscriptions/dog-food", spaceID: "shopping",
             title: "Dog Food Subscription - Pet Supplies",
             text: """
             Set up a recurring delivery of grain free dog food, delivered every four weeks so your pet \
             never runs out.
             """),
        page("shop10", "homedepot.com", "reviews/cordless-drill", spaceID: "shopping",
             title: "Cordless Drill Review - Home Improvement",
             text: """
             This cordless drill offers plenty of torque for home improvement projects, with a long \
             lasting battery and a comfortable grip for extended use.
             """),
    ]

    static let queries: [FixtureQuery] = [
        FixtureQuery(query: "the tab that I used to search flight to Milan", expectedID: "trv1"),
        FixtureQuery(query: "where did I book my hotel in Milan", expectedID: "trv2"),
        FixtureQuery(query: "that github PR about sync", expectedID: "dev1"),
        FixtureQuery(query: "the recipe with lentils", expectedID: "shop7"),
        FixtureQuery(query: "what train did I take from Milan to Florence", expectedID: "trv9"),
        FixtureQuery(query: "my rental car pickup in Milan", expectedID: "trv3"),
        FixtureQuery(query: "day by day plan for my Italy trip", expectedID: "trv4"),
        FixtureQuery(query: "did my visa get approved", expectedID: "trv5"),
        FixtureQuery(query: "what does my travel insurance cover", expectedID: "trv6"),
        FixtureQuery(query: "packing list for Europe", expectedID: "trv7"),
        FixtureQuery(query: "euro exchange rate page", expectedID: "trv8"),
        FixtureQuery(query: "stack overflow question about Codable", expectedID: "dev2"),
        FixtureQuery(query: "GRDB migrations documentation", expectedID: "dev3"),
        FixtureQuery(query: "kubernetes deployment yaml", expectedID: "dev4"),
        FixtureQuery(query: "which build failed in CI", expectedID: "dev5"),
        FixtureQuery(query: "duplicate sidebar items after reconnecting", expectedID: "dev6"),
        FixtureQuery(query: "terraform vpc module", expectedID: "dev9"),
        FixtureQuery(query: "new AI chip announcement", expectedID: "news1"),
        FixtureQuery(query: "earthquake off the coast", expectedID: "news3"),
        FixtureQuery(query: "championship overtime win", expectedID: "news4"),
        FixtureQuery(query: "stock market earnings today", expectedID: "news6"),
        FixtureQuery(query: "new exoplanet discovered", expectedID: "news8"),
        FixtureQuery(query: "noise cancelling headphones I was looking at", expectedID: "shop1"),
        FixtureQuery(query: "flash sale on laptops", expectedID: "shop5"),
        FixtureQuery(query: "מזג האוויר במילאנו מחר", expectedID: "trv10"),
    ]
}
