describe("Bibliographic checkout history", () => {
    // Ids far above anything in the sample data
    const first_issue_id = 9000000;
    const returned = 101;

    beforeEach(() => {
        cy.login();
        cy.title().should("eq", "Koha staff interface");
        cy.task("insertSampleBiblio", { item_count: 1 }).then(objects => {
            cy.wrap(objects).as("objects");
            for (let i = 0; i < returned; i++) {
                cy.task("query", {
                    sql: "INSERT INTO old_issues (issue_id, itemnumber, issuedate, date_due, returndate) VALUES (?, ?, DATE_ADD('2020-01-01', INTERVAL ? DAY), '2030-01-01', NOW())",
                    values: [first_issue_id + i, objects.items[0].item_id, i],
                });
            }
        });
    });

    afterEach(function () {
        cy.task("query", {
            sql: "DELETE FROM old_issues WHERE issue_id >= ?",
            values: [first_issue_id],
        });
        cy.task("deleteSampleObjects", [this.objects]);
    });

    it("pages returned checkouts, newest first", function () {
        cy.visit(
            `/cgi-bin/koha/catalogue/issuehistory.pl?biblionumber=${this.objects.biblio.biblio_id}`
        );
        cy.contains("h2", `Checked out ${returned} times`);
        cy.get("#table_issues tbody tr").should("have.length", 100);
        cy.get("#table_issues tbody tr").first().contains("04/10/2020");

        cy.get("#pagination_bottom").contains("a", "2").click();
        cy.contains("h2", `Checked out ${returned} times`);
        cy.get("#table_issues tbody tr").should("have.length", 1);
        cy.get("#table_issues tbody tr").first().contains("01/01/2020");
    });
});
