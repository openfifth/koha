// The OPAC must not show the records it hides as bound with an item

const prefs = [
    "EnableBoundWithItems",
    "OpacSuppression",
    "OpacSuppressionByIPRange",
    "OpacHiddenItems",
    "OpacHiddenItemsHidesRecord",
];

// Sets system preferences through the staff svc endpoint with cy.request()
// only. A visit to the staff interface would make the OPAC pages another
// origin, and basket.js then fails to read parent.document. Same method as
// OPAC/SCO_spec.ts.
const setSysprefs = (values: Record<string, string>) =>
    cy
        .env(["apiUsername", "apiPassword"])
        .then(({ apiUsername, apiPassword }) =>
            cy
                .request("/cgi-bin/koha/mainpage.pl?logout.x=1")
                .then(loginPage => {
                    const csrfForLogin = (loginPage.body as string).match(
                        /<meta name="csrf-token" content="([^"]+)"/
                    )?.[1];
                    if (!csrfForLogin)
                        throw new Error("CSRF token not found on login page");

                    cy.request({
                        method: "POST",
                        url: "/cgi-bin/koha/mainpage.pl",
                        headers: {
                            "Content-Type": "application/x-www-form-urlencoded",
                        },
                        body: [
                            `login_userid=${encodeURIComponent(apiUsername)}`,
                            `login_password=${encodeURIComponent(apiPassword)}`,
                            `csrf_token=${encodeURIComponent(csrfForLogin)}`,
                            `login_op=cud-login`,
                        ].join("&"),
                    }).then(mainPage => {
                        const csrfForSvc = (mainPage.body as string).match(
                            /<meta name="csrf-token" content="([^"]+)"/
                        )?.[1];
                        if (!csrfForSvc)
                            throw new Error(
                                "CSRF token not found on main page"
                            );

                        for (const [variable, value] of Object.entries(
                            values
                        )) {
                            cy.request({
                                method: "POST",
                                url: "/cgi-bin/koha/svc/config/systempreferences",
                                headers: {
                                    "Content-Type":
                                        "application/x-www-form-urlencoded",
                                    "CSRF-TOKEN": csrfForSvc,
                                },
                                body: `pref_${encodeURIComponent(variable)}=${encodeURIComponent(value)}`,
                            });
                        }
                    });
                })
        );

const bindItem = (itemnumber, biblionumber) =>
    cy.task("query", {
        sql: "INSERT INTO item_biblio_links (itemnumber, biblionumber, link_type) VALUES (?, ?, 'binding')",
        values: [itemnumber, biblionumber],
    });

const boundWithLink = biblionumber =>
    `td.bound_with a[href$="biblionumber=${biblionumber}"]`;

const checkOpacRecord = (biblionumber, shown, hidden) => {
    cy.visitOpac(`/cgi-bin/koha/opac-detail.pl?biblionumber=${biblionumber}`);
    cy.get("#holdingst").should("exist");
    shown.forEach(n => cy.get(boundWithLink(n)).should("exist"));
    hidden.forEach(n => cy.get(boundWithLink(n)).should("not.exist"));
};

describe("OPAC bound-with records", () => {
    beforeEach(() => {
        // The first visit to the OPAC origin reloads the spec and runs the
        // test again from the start. Do it before the data is made.
        cy.visitOpac("/cgi-bin/koha/opac-main.pl");

        for (const pref of prefs) {
            cy.task("query", {
                sql: "SELECT value FROM systempreferences WHERE variable=?",
                values: [pref],
            }).then(rows => cy.wrap(rows[0]?.value ?? "").as(`pref_${pref}`));
        }
        setSysprefs({
            EnableBoundWithItems: "1",
            OpacSuppression: "0",
            OpacHiddenItemsHidesRecord: "0",
            OpacHiddenItems: "",
        });

        // Record A holds the item. Records B and C have no items and are
        // bound to it. Record D has its own item and is bound to it too.
        cy.task("insertSampleBiblio", { item_count: 1 }).then(home => {
            cy.wrap(home).as("home");
            const itemnumber = home.items[0].item_id;
            cy.task("insertSampleBiblio", { item_count: 0 }).then(b => {
                cy.wrap(b).as("bound_b");
                bindItem(itemnumber, b.biblio.biblio_id);
            });
            cy.task("insertSampleBiblio", { item_count: 0 }).then(c => {
                cy.wrap(c).as("bound_c");
                bindItem(itemnumber, c.biblio.biblio_id);
            });
            cy.task("insertSampleBiblio", { item_count: 1 }).then(d => {
                cy.wrap(d).as("bound_d");
                bindItem(itemnumber, d.biblio.biblio_id);
            });
        });
    });

    afterEach(function () {
        cy.task("query", {
            sql: "DELETE FROM item_biblio_links WHERE itemnumber=?",
            values: [this.home.items[0].item_id],
        });
        cy.task("deleteSampleObjects", [
            this.bound_b,
            this.bound_c,
            this.bound_d,
            this.home,
        ]);
        setSysprefs(
            Object.fromEntries(prefs.map(pref => [pref, this[`pref_${pref}`]]))
        );
    });

    it("does not show a record suppressed in the OPAC", function () {
        const a = this.home.biblio.biblio_id;
        const b = this.bound_b.biblio.biblio_id;
        const c = this.bound_c.biblio.biblio_id;

        setSysprefs({ OpacSuppression: "1", OpacSuppressionByIPRange: "" });
        cy.task("query", {
            sql: "UPDATE biblio SET opac_suppressed=1 WHERE biblionumber=?",
            values: [c],
        });

        checkOpacRecord(a, [b], [c]);
        checkOpacRecord(b, [a], [c]);
    });

    it("does not show a record whose items are all hidden in the OPAC", function () {
        const a = this.home.biblio.biblio_id;
        const b = this.bound_b.biblio.biblio_id;
        const d = this.bound_d.biblio.biblio_id;

        checkOpacRecord(a, [d], []);

        cy.task("query", {
            sql: "SELECT barcode FROM items WHERE itemnumber=?",
            values: [this.bound_d.items[0].item_id],
        }).then(rows =>
            setSysprefs({
                OpacHiddenItems: `barcode: ["${rows[0].barcode}"]`,
                OpacHiddenItemsHidesRecord: "1",
            })
        );

        checkOpacRecord(a, [b], [d]);
    });
});
