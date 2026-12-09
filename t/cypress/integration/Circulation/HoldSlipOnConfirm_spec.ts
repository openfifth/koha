// End-to-end test for "Don't check out, confirm hold, and print slip" on
// circ/circulation.pl.
//
// The slip popup has to be opened from the click, or the browser blocks it,
// but the slip itself must only be requested once the hold has been confirmed.
// Requesting it at the same time as the confirmation races with it, and the
// values set on confirmation (waiting date, expiration date) can be missing
// from the slip.

const LOGGED_IN_LIBRARY = "CPL";

let cleanupObjects = [];
let originalSlip;

function dbQuery(sql, values = []) {
    return cy.task("query", { sql, values });
}

describe("Circulation - confirm a hold and print its slip", () => {
    let patron, item, hold;
    // The calls made to window.open by the pages, across page loads
    let opened;

    before(() => {
        dbQuery(
            "SELECT content FROM letter WHERE module='circulation' AND code='HOLD_SLIP' AND branchcode='' AND message_transport_type='email'"
        ).then(rows => {
            originalSlip = rows[0].content;
        });
    });

    beforeEach(() => {
        cleanupObjects = [];
        opened = [];
        cy.login();
        cy.title().should("eq", "Koha staff interface");

        // Print the expiration date unformatted, to compare it with the database
        dbQuery(
            "UPDATE letter SET content='EXPIRY:[% hold.expirationdate %]' WHERE module='circulation' AND code='HOLD_SLIP' AND branchcode='' AND message_transport_type='email'"
        );

        cy.task("insertSampleBiblio", { item_count: 1 }).then(objects => {
            cleanupObjects.push(objects);
            item = objects.items[0];
            return dbQuery(
                "UPDATE items SET homebranch=?, holdingbranch=? WHERE itemnumber=?",
                [LOGGED_IN_LIBRARY, LOGGED_IN_LIBRARY, item.item_id]
            );
        });
        // The hold is inserted directly: the generated sample hold is rejected
        // by the REST API, as it includes the embedded "debits" property
        cy.task("insertSamplePatron", {
            library: { library_id: LOGGED_IN_LIBRARY },
        }).then(objects => {
            cleanupObjects.push(objects);
            cleanupObjects.push({ category: objects.patron_category });
            return dbQuery(
                "INSERT INTO reserves (borrowernumber, biblionumber, itemnumber, branchcode, reservedate, priority) VALUES (?, ?, ?, ?, CURDATE(), 1)",
                [
                    objects.patron.patron_id,
                    item.biblio_id,
                    item.item_id,
                    LOGGED_IN_LIBRARY,
                ]
            ).then(result => {
                hold = { hold_id: result.insertId };
            });
        });
        cy.task("insertSamplePatron", {
            library: { library_id: LOGGED_IN_LIBRARY },
        }).then(objects => {
            cleanupObjects.push(objects);
            cleanupObjects.push({ category: objects.patron_category });
            patron = objects.patron;
        });

        // Record the calls to window.open rather than opening popups
        cy.on("window:before:load", win => {
            win.open = (url, name) => {
                opened.push({
                    url,
                    name,
                    // Whether the hold is still waiting for its confirmation
                    // on the page making the call
                    unconfirmed: !!win.document.querySelector(
                        "#hold-confirm-print-slip"
                    ),
                });
                return null;
            };
        });
    });

    afterEach(() => {
        dbQuery("DELETE FROM reserves WHERE reserve_id=?", [hold.hold_id]);
        dbQuery("DELETE FROM old_reserves WHERE reserve_id=?", [hold.hold_id]);
        dbQuery(
            "UPDATE letter SET content=? WHERE module='circulation' AND code='HOLD_SLIP' AND branchcode='' AND message_transport_type='email'",
            [originalSlip]
        );
        cy.then(() => cy.task("deleteSampleObjects", cleanupObjects));
    });

    it("should request the slip only once the hold is confirmed", () => {
        cy.visit(
            `/cgi-bin/koha/circ/circulation.pl?borrowernumber=${patron.patron_id}`
        );
        cy.get("#barcode").type(`${item.external_id}{enter}`);
        cy.contains("Please confirm checkout");

        cy.contains("button", "confirm hold, and print slip").click();

        // The confirmation has been made and the page it responds with loaded
        cy.get("#hold-confirm-print-slip").should("not.exist");
        cy.contains("Checking out to");

        // Retried until the response page scripts have run
        cy.wrap(opened).should(() => {
            const slip_url = `hold-transfer-slip.pl?reserve_id=${hold.hold_id}`;
            const slip_calls = opened.filter(o => o.url.startsWith(slip_url));
            expect(slip_calls, "calls opening the slip").to.have.length(1);

            // The slip must not be requested from the page offering to
            // confirm the hold: that races with the confirmation
            expect(
                slip_calls[0].unconfirmed,
                "slip requested before the hold was confirmed"
            ).to.be.false;

            // A popup is still opened from the click, or the browser blocks
            // it, and the slip loads into that same named window
            const blank_calls = opened.filter(o => o.url === "");
            expect(
                blank_calls,
                "blank popups opened from the click"
            ).to.have.length(1);
            expect(blank_calls[0].unconfirmed).to.be.true;
            expect(blank_calls[0].name).to.eq(slip_calls[0].name);
        });

        // The hold is waiting, and the slip printed now shows its expiration date
        dbQuery(
            "SELECT found, DATE_FORMAT(expirationdate, '%Y-%m-%d') AS expirationdate FROM reserves WHERE reserve_id=?",
            [hold.hold_id]
        ).then(rows => {
            expect(rows[0].found).to.eq("W");
            expect(rows[0].expirationdate).to.match(/^\d{4}-\d{2}-\d{2}$/);
            cy.request(
                `/cgi-bin/koha/circ/hold-transfer-slip.pl?reserve_id=${hold.hold_id}`
            ).then(response => {
                expect(response.body).to.contain(
                    `EXPIRY:${rows[0].expirationdate}`
                );
            });
        });
    });
});
