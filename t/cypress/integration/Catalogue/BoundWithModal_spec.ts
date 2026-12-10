// The bound-with modal is a Vue island with no Pinia store. These tests run
// with EnableBooking off, so no other island on the page installs one.

const prefs = ["EnableBoundWithItems", "EnableBooking"];
// Other modals on the page also have the .modal class
const MODAL = "bound-with-modal .modal";

describe("Bound-with modal", () => {
    beforeEach(() => {
        cy.login();
        cy.title().should("eq", "Koha staff interface");

        // The modal must not need the main store
        cy.on("uncaught:exception", err => {
            expect(err.message).not.to.contain("getActivePinia");
        });

        for (const pref of prefs) {
            cy.task("query", {
                sql: "SELECT value FROM systempreferences WHERE variable=?",
                values: [pref],
            }).then(rows => cy.wrap(rows[0]?.value ?? "0").as(`pref_${pref}`));
        }
        cy.set_syspref("EnableBoundWithItems", "1");
        cy.set_syspref("EnableBooking", "0");

        // Record A holds the item, record B is bound to it
        cy.task("insertSampleBiblio", { item_count: 1 }).then(home => {
            cy.wrap(home).as("home");
            cy.task("insertSampleBiblio", { item_count: 0 }).then(bound => {
                cy.wrap(bound).as("bound");
                cy.task("query", {
                    sql: "INSERT INTO item_biblio_links (itemnumber, biblionumber, link_type) VALUES (?, ?, 'binding')",
                    values: [home.items[0].item_id, bound.biblio.biblio_id],
                });
            });
        });
    });

    afterEach(function () {
        // Leave the record page first: a reload after a removal still loads
        // the holdings table, which fails when its records are deleted
        cy.visit("/cgi-bin/koha/mainpage.pl");
        cy.task("query", {
            sql: "DELETE FROM item_biblio_links WHERE itemnumber=?",
            values: [this.home.items[0].item_id],
        });
        cy.task("deleteSampleObjects", [this.bound, this.home]);
        for (const pref of prefs) {
            cy.set_syspref(pref, this[`pref_${pref}`]);
        }
    });

    // Islands hydrate when the browser is idle. A click before that sends
    // the open event to no listener, so wait for the island.
    const visitRecord = (biblio_id, hash = "") => {
        cy.visit(
            `/cgi-bin/koha/catalogue/detail.pl?biblionumber=${biblio_id}${hash}`,
            {
                onBeforeLoad(win) {
                    win.document.addEventListener(
                        "koha:island-loaded",
                        (e: CustomEvent) => {
                            if (e.detail.name === "bound-with-modal") {
                                (win as any).boundWithModalLoaded = true;
                            }
                        }
                    );
                },
            }
        );
        cy.window().its("boundWithModalLoaded").should("eq", true);
    };

    // Open the modal from the holdings table of record A, and start to
    // remove the link to record B
    const startUnlink = biblio_id => {
        cy.intercept("GET", `/api/v1/biblios/${biblio_id}/items*`).as(
            "getItems"
        );
        visitRecord(biblio_id);
        cy.wait("@getItems");
        cy.get("#holdings_table .bound-with-manage").first().click();
        cy.get(MODAL).contains("button", "Remove link").click();
        cy.get(`${MODAL} .modal-title`).should(
            "contain",
            "Remove bound-with link"
        );
    };

    it("removes a link", function () {
        cy.intercept("DELETE", "/api/v1/biblios/*/item_biblio_links/*").as(
            "unlink"
        );
        startUnlink(this.home.biblio.biblio_id);
        // The confirm step names the item and the record
        cy.get(`${MODAL} .modal-body`).should(
            "contain.text",
            `Are you sure you want to remove the bound-with link between item ${this.home.items[0].external_id} and ${this.bound.biblio.title}?`
        );
        cy.get(`${MODAL} .modal-footer`)
            .contains("button", "Remove link")
            .click();
        cy.wait("@unlink").its("response.statusCode").should("eq", 204);

        cy.task("query", {
            sql: "SELECT COUNT(*) AS count FROM item_biblio_links WHERE itemnumber=?",
            values: [this.home.items[0].item_id],
        }).then(rows => expect(rows[0].count).to.eq(0));
    });

    it("is an accessible modal", function () {
        cy.intercept(
            "GET",
            `/api/v1/biblios/${this.home.biblio.biblio_id}/items*`
        ).as("getItems");
        visitRecord(this.home.biblio.biblio_id);
        cy.wait("@getItems");
        cy.get("#holdings_table .bound-with-manage").first().click();

        cy.get(MODAL).should("have.attr", "aria-modal", "true");
        cy.focused().closest(MODAL).should("exist");

        // The focus cannot go to the page behind the modal
        cy.get("#holdings_table .bound-with-manage").first().focus();
        cy.focused().closest(MODAL).should("exist");

        // Escape in the confirm step goes back to the list
        cy.get(MODAL).contains("button", "Remove link").click();
        cy.focused().closest(MODAL).should("exist");
        cy.focused().type("{esc}");
        cy.get(`${MODAL} .modal-title`).should("contain", "Bound-with links");

        // Escape closes the modal and gives the focus back to its opener
        cy.focused().type("{esc}");
        cy.get(MODAL).should("not.exist");
        cy.focused().should("have.class", "bound-with-manage");
    });

    it("links the barcode to the item details of the record being viewed", function () {
        const homeId = this.home.biblio.biblio_id;
        const boundId = this.bound.biblio.biblio_id;
        const barcodeLink = `#holdings_table a[href*="moredetail.pl"]`;

        cy.intercept("GET", "/api/v1/biblios/*/items*").as("getItems");
        visitRecord(homeId);
        cy.wait("@getItems");
        cy.get(barcodeLink)
            .should("have.attr", "href")
            .and("contain", `biblionumber=${homeId}&`);

        // On the bound record, the item details show the record that holds it
        visitRecord(boundId);
        cy.wait("@getItems");
        cy.get(barcodeLink)
            .should("have.attr", "href")
            .and("contain", `biblionumber=${boundId}&`);
        cy.get(barcodeLink).click();
        cy.get(".bound_with_native")
            .should("contain", "Item record lives on:")
            .find(`a[href$="biblionumber=${homeId}"]`)
            .should("exist");
    });

    it("shows the holds warning and removes the link with force", function () {
        cy.intercept("DELETE", "/api/v1/biblios/*/item_biblio_links/*", req => {
            if (req.url.includes("force=1")) {
                req.reply({ statusCode: 204 });
            } else {
                req.reply({
                    statusCode: 409,
                    body: {
                        error: "Holds exist for the item on the linked bibliographic record",
                        error_code: "holds_exist",
                    },
                });
            }
        }).as("unlink");
        startUnlink(this.home.biblio.biblio_id);

        cy.get(`${MODAL} .modal-footer`)
            .contains("button", "Remove link")
            .click();
        cy.wait("@unlink");
        cy.get(`${MODAL} .alert-warning`).should(
            "contain",
            "Holds exist for this item on the linked record"
        );

        cy.get(`${MODAL} .modal-footer`)
            .contains("button", "Remove anyway")
            .click();
        cy.wait("@unlink").its("request.url").should("contain", "force=1");
    });

    it("shows other removal errors in the modal", function () {
        cy.intercept("DELETE", "/api/v1/biblios/*/item_biblio_links/*", {
            statusCode: 500,
            body: { error: "Something broke" },
        }).as("unlink");
        startUnlink(this.home.biblio.biblio_id);

        cy.get(`${MODAL} .modal-footer`)
            .contains("button", "Remove link")
            .click();
        cy.wait("@unlink");
        cy.get(`${MODAL} .alert-warning`).should("contain", "Something broke");
        cy.get(`${MODAL} .modal-footer`)
            .contains("button", "Remove link")
            .should("not.be.disabled");
    });

    it("shows link errors in the modal", function () {
        cy.intercept("POST", "/api/v1/biblios/*/item_biblio_links", {
            statusCode: 409,
            body: {
                error: "This item is already linked to this bibliographic record",
            },
        }).as("link");

        // The #boundwith hash opens the modal in barcode mode
        visitRecord(this.bound.biblio.biblio_id, "#boundwith");
        cy.get("#bound-with-barcode").type(this.home.items[0].external_id);
        cy.get(`${MODAL} .modal-footer`).contains("button", "Link").click();
        cy.wait("@link");
        cy.get(`${MODAL} .alert-warning`).should(
            "contain",
            "This item is already linked to this bibliographic record"
        );
    });
});
