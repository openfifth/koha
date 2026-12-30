describe("EnableClosedStackRequests staff workflow", () => {
    const preference = "EnableClosedStackRequests";
    const home = "/cgi-bin/koha/circ/circulation-home.pl";
    const queue = "/cgi-bin/koha/circ/closed-stack-requests.pl";
    let originalPreference;

    before(() => {
        cy.task("query", {
            sql: "SELECT value FROM systempreferences WHERE variable = ?",
            values: [preference],
        }).then(rows => {
            originalPreference = rows.length ? rows[0].value : undefined;
            // Seed the switch on the original feature series as well, so the
            // same browser oracle can exercise the code before this patch.
            cy.task("query", {
                sql: "INSERT IGNORE INTO systempreferences (variable, value) VALUES (?, ?)",
                values: [preference, "1"],
            });
        });
    });

    after(() => {
        if (originalPreference !== undefined) {
            cy.login();
            cy.set_syspref(preference, originalPreference);
        } else {
            cy.task("query", {
                sql: "DELETE FROM systempreferences WHERE variable = ?",
                values: [preference],
            });
        }
    });

    it("exposes the queue when enabled", () => {
        cy.login();
        cy.set_syspref(preference, "1");
        cy.visit(home);
        cy.get(`a.circ-button[href='${queue}']`).should("be.visible").click();
        cy.location("pathname").should("eq", queue);
        cy.get("h1").should("contain", "Closed stack requests");
    });

    it("hides and rejects the queue while ordinary holds reports remain available", () => {
        cy.login();
        cy.set_syspref(preference, "0");
        cy.visit(home);
        cy.get(`a[href='${queue}']`).should("not.exist");
        cy.get("a.circ-button[href*='holdsqueue.pl']").should("be.visible");
        cy.get("a.circ-button[href*='pendingreserves.pl']").should(
            "be.visible"
        );
        cy.visit(queue);
        cy.location("pathname").should("eq", home);
    });

    it("restores the queue after re-enabling", () => {
        cy.login();
        cy.set_syspref(preference, "1");
        cy.visit(home);
        cy.get(`a.circ-button[href='${queue}']`).should("be.visible");
    });

    describe("rendered closed stack controls", () => {
        let objects;
        let sample;
        let patronId;
        let holdIds;
        let runtimeErrors;

        beforeEach(() => {
            objects = [];
            holdIds = [];
            patronId = undefined;
            runtimeErrors = [];
            cy.on("window:before:load", win => {
                win.addEventListener("error", event => {
                    if (!event.message?.includes("ResizeObserver loop")) {
                        runtimeErrors.push(event.message);
                    }
                });
                win.addEventListener("unhandledrejection", event => {
                    runtimeErrors.push(
                        event.reason?.message || String(event.reason)
                    );
                });
            });
            cy.login();
            cy.set_syspref(preference, "1");
            cy.task("insertSampleBiblio", {
                item_count: 3,
                item_values: [
                    { is_closed_stack: true },
                    { is_closed_stack: true },
                    { is_closed_stack: false },
                ],
            }).then(created => {
                sample = created;
                objects.push(created);
                cy.task("insertSamplePatron", {
                    library: { library_id: sample.libraries[0].library_id },
                    patronValues: { expiry_date: "2099-01-01" },
                }).then(({ patron, patron_category }) => {
                    patronId = patron.patron_id;
                    objects.push({ patron, category: patron_category });
                    sample.items.forEach((item, index) => {
                        cy.task("query", {
                            sql: "INSERT INTO reserves (borrowernumber, biblionumber, itemnumber, branchcode, reservedate, priority, item_level_hold, closed_stack_request) VALUES (?, ?, ?, ?, CURRENT_DATE, ?, 1, ?)",
                            values: [
                                patronId,
                                sample.biblio.biblio_id,
                                item.item_id,
                                sample.libraries[0].library_id,
                                index + 1,
                                index < 2 ? 1 : 0,
                            ],
                        }).then(row => holdIds.push(row.insertId));
                    });
                });
            });
        });

        afterEach(function () {
            const alreadyFailed = this.currentTest?.state === "failed";
            if (patronId) {
                for (const table of ["issues", "reserves", "old_reserves"]) {
                    cy.task("query", {
                        sql: `DELETE FROM ${table} WHERE borrowernumber = ?`,
                        values: [patronId],
                    });
                }
            }
            cy.task("deleteSampleObjects", objects);
            if (!alreadyFailed) {
                cy.then(
                    () =>
                        expect(runtimeErrors, "No JavaScript failures").to.be
                            .empty
                );
            }
        });

        const row = index =>
            cy.contains(
                "#closed-stack-requests tbody tr",
                sample.items[index].external_id
            );

        it("lists only the stack requests and filters them", () => {
            cy.visit(queue);
            cy.get("#library").select(sample.libraries[0].library_id);
            cy.get("#library").select("");
            row(0).should("contain", "Requested");
            row(1).should("contain", "Requested");
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[2].external_id
            );
            cy.get("#closed-stack-requests_wrapper input[type='search']").type(
                sample.items[1].external_id
            );
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[0].external_id
            );
        });

        it("moves a request to the Being retrieved tab when its slip is printed", () => {
            cy.visit(queue);
            cy.get("#library").select("");
            // Keep the slip in this window, without its print dialog
            cy.intercept("POST", queue, req => {
                req.continue(res => {
                    res.body = res.body.replace(/window\.print\(\)/g, "");
                });
            });
            cy.get("#print-slip-form").invoke("removeAttr", "target");
            row(0).find("button.print-slip").click();
            cy.get("body").should("contain", sample.items[0].external_id);
            cy.task("query", {
                sql: "SELECT found FROM reserves WHERE reserve_id = ?",
                values: [holdIds[0]],
            }).should("deep.equal", [{ found: "P" }]);
            cy.visit(queue);
            cy.get("#library").select("");
            row(1).should("exist");
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[0].external_id
            );
            cy.get("#status-tabs [data-status='P']").click();
            row(0).should("contain", "Being retrieved");
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[1].external_id
            );
        });

        it("leaves a request for a later date off the list until then", () => {
            cy.task("query", {
                sql: "UPDATE reserves SET reservedate = DATE_ADD(CURRENT_DATE, INTERVAL 10 DAY) WHERE reserve_id = ?",
                values: [holdIds[1]],
            });
            cy.visit(queue);
            cy.get("#library").select("");
            row(0).should("exist");
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[1].external_id
            );
        });

        it("cancels only the chosen request", () => {
            cy.visit(queue);
            cy.get("#library").select("");
            row(0).find("button.cancel-request").click();
            cy.get("#cancelModalConfirmBtn").should("be.visible").click();
            cy.contains("The request has been cancelled.");
            cy.get("#library").select("");
            cy.get("#closed-stack-requests tbody").should(
                "not.contain",
                sample.items[0].external_id
            );
            row(1).should("exist");
            cy.task("query", {
                sql: "SELECT reserve_id FROM old_reserves WHERE reserve_id = ? AND cancellationdate IS NOT NULL",
                values: [holdIds[0]],
            }).should("have.length", 1);
        });

        it("labels stack requests in the record's holds", () => {
            cy.visit(
                `/cgi-bin/koha/reserve/request.pl?biblionumber=${sample.biblio.biblio_id}`
            );
            cy.contains(
                "table[id^='patron_holds_table_'] tbody tr",
                sample.items[0].external_id
            ).should("contain", "Stack request");
            cy.contains(
                "table[id^='patron_holds_table_'] tbody tr",
                sample.items[2].external_id
            ).should("not.contain", "Stack request");
        });

        it("keeps the priority choices and offers no way to move a request", () => {
            cy.visit(
                `/cgi-bin/koha/reserve/request.pl?biblionumber=${sample.biblio.biblio_id}`
            );
            cy.contains(
                "table[id^='patron_holds_table_'] tbody tr",
                sample.items[0].external_id
            ).within(() => {
                cy.get("select.rank-request option").should(
                    "have.length.at.least",
                    3
                );
                cy.get(".toggle-suspend").should("not.exist");
                cy.get("select.change_hold_type").should("not.exist");
                cy.get(".toggle_lowest").should("not.exist");
            });
            cy.contains(
                "table[id^='patron_holds_table_'] tbody tr",
                sample.items[2].external_id
            )
                .find(".toggle-suspend")
                .should("exist");
        });

        it("words the check-in dialog for a stack request", () => {
            cy.visit("/cgi-bin/koha/circ/returns.pl");
            cy.get("#barcode").type(`${sample.items[0].external_id}{enter}`);
            cy.get(".modal.show")
                .should("contain", "Stack request")
                .and("contain", "Stack request for:")
                .and("contain", "Confirm stack request")
                .and("not.contain", "Hold for")
                .and("not.contain", "Confirm hold")
                .and("not.contain", "Hold found");
        });

        it("marks stack copies to fetch on the pull list and holds queue", () => {
            const other = "ClosedStackCopiesFillTitleHolds";
            cy.set_syspref(other, "1");
            cy.task("query", {
                sql: "DELETE FROM reserves WHERE borrowernumber = ?",
                values: [patronId],
            });
            cy.task("query", {
                sql: "UPDATE items SET is_closed_stack = 1 WHERE biblionumber = ?",
                values: [sample.biblio.biblio_id],
            });
            cy.task("query", {
                sql: "INSERT INTO reserves (borrowernumber, biblionumber, branchcode, reservedate, priority) VALUES (?, ?, ?, CURRENT_DATE, 1)",
                values: [
                    patronId,
                    sample.biblio.biblio_id,
                    sample.libraries[0].library_id,
                ],
            }).then(row => {
                cy.task("query", {
                    sql: "INSERT INTO tmp_holdsqueue (biblionumber, itemnumber, barcode, borrowernumber, reservedate, title, holdingbranch, pickbranch, item_level_request, surname) VALUES (?, ?, ?, ?, CURRENT_DATE, ?, ?, ?, 0, 'Test')",
                    values: [
                        sample.biblio.biblio_id,
                        sample.items[0].item_id,
                        sample.items[0].external_id,
                        patronId,
                        sample.biblio.title,
                        sample.libraries[0].library_id,
                        sample.libraries[0].library_id,
                    ],
                });
                cy.task("query", {
                    sql: "INSERT INTO hold_fill_targets (borrowernumber, biblionumber, itemnumber, source_branchcode, item_level_request, reserve_id) VALUES (?, ?, ?, ?, 0, ?)",
                    values: [
                        patronId,
                        sample.biblio.biblio_id,
                        sample.items[0].item_id,
                        sample.libraries[0].library_id,
                        row.insertId,
                    ],
                });
            });

            cy.visit("/cgi-bin/koha/circ/pendingreserves.pl");
            cy.contains("#holdst tbody tr", sample.items[0].external_id).should(
                "contain",
                "Closed stack"
            );
            cy.visit("/cgi-bin/koha/circ/view_holdsqueue.pl?run_report=1");
            cy.contains("#holdst tbody tr", sample.items[0].external_id).should(
                "contain",
                "Closed stack"
            );
            for (const table of ["tmp_holdsqueue", "hold_fill_targets"]) {
                cy.task("query", {
                    sql: `DELETE FROM ${table} WHERE biblionumber = ?`,
                    values: [sample.biblio.biblio_id],
                });
            }
            cy.set_syspref(other, "0");
        });

        it("lends a requested not for loan copy on site", () => {
            cy.task("query", {
                sql: "UPDATE items SET notforloan = 1 WHERE itemnumber = ?",
                values: [sample.items[0].item_id],
            });
            cy.visit(
                `/cgi-bin/koha/circ/circulation.pl?borrowernumber=${patronId}`
            );
            cy.get("#barcode").type(`${sample.items[0].external_id}{enter}`);
            // The checkouts table loads on demand; the barcode box returns when done
            cy.get("#barcode").should("have.value", "");
            cy.location("pathname").should("contain", "circulation.pl");
            cy.task("query", {
                sql: "SELECT onsite_checkout, DATE_FORMAT(date_due, '%H:%i') AS due, DATE(date_due) = CURRENT_DATE AS today FROM issues WHERE itemnumber = ?",
                values: [sample.items[0].item_id],
            }).then(rows => {
                expect(rows).to.deep.equal([
                    { onsite_checkout: 1, due: "23:59", today: 1 },
                ]);
            });
            cy.task("query", {
                sql: "DELETE FROM issues WHERE itemnumber = ?",
                values: [sample.items[0].item_id],
            });
        });

        it("words the button for what placing would do", () => {
            const detail = `/cgi-bin/koha/catalogue/detail.pl?biblionumber=${sample.biblio.biblio_id}`;
            cy.task("query", {
                sql: "DELETE FROM reserves WHERE borrowernumber = ?",
                values: [patronId],
            });
            cy.visit(detail);
            cy.get("#placehold").should(
                "contain",
                "Place hold or stack request"
            );
            cy.task("query", {
                sql: "UPDATE items SET is_closed_stack = 1 WHERE itemnumber = ?",
                values: [sample.items[2].item_id],
            });
            cy.visit(detail);
            cy.get("#placehold").should("contain", "Place stack request");
            cy.set_syspref(preference, "0");
            cy.visit(detail);
            cy.get("#placehold")
                .should("contain", "Place hold")
                .and("not.contain", "stack");
            // Leave the page before its records are deleted under it
            cy.get("#holdings_table tbody tr").should("exist");
            cy.window().then(win => (win.location.href = "about:blank"));
        });
    });
});
