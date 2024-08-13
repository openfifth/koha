import HttpClient from "./http-client";

import ERMAPIClient from "@fetch/erm-api-client";
import PatronAPIClient from "@fetch/patron-api-client";
import LibraryAPIClient from "@fetch/library-api-client";
import AcquisitionAPIClient from "@fetch/acquisition-api-client";
import AdditionalFieldsAPIClient from "@fetch/additional-fields-api-client";
import AVAPIClient from "@fetch/authorised-values-api-client";
import CashAPIClient from "@fetch/cash-api-client";
import ItemAPIClient from "@fetch/item-api-client";
import ImportBatchProfilesAPIClient from "@fetch/import-batch-profiles-api-client";
import RecordMatchersAPIClient from "@fetch/record-matchers-api-client";
import MARCModificationTemplatesAPIClient from "@fetch/marc-modification-templates-api-client";
import RecordSourcesAPIClient from "@fetch/record-sources-api-client";
import SysprefAPIClient from "@fetch/system-preferences-api-client";
import SIP2APIClient from "@fetch/sip2-api-client";
import PreservationAPIClient from "@fetch/preservation-api-client";
import CircRuleAPIClient from "@fetch/circulation-rules-api-client";

export const APIClient = {
    erm: new ERMAPIClient(HttpClient),
    patron: new PatronAPIClient(HttpClient),
    library: new LibraryAPIClient(HttpClient),
    acquisition: new AcquisitionAPIClient(HttpClient),
    additional_fields: new AdditionalFieldsAPIClient(HttpClient),
    authorised_values: new AVAPIClient(HttpClient),
    cash: new CashAPIClient(HttpClient),
    item: new ItemAPIClient(HttpClient),
    sysprefs: new SysprefAPIClient(HttpClient),
    sip2: new SIP2APIClient(HttpClient),
    preservation: new PreservationAPIClient(HttpClient),
    import_batch_profiles: new ImportBatchProfilesAPIClient(HttpClient),
    record_matchers: new RecordMatchersAPIClient(HttpClient),
    marc_modification_templates: new MARCModificationTemplatesAPIClient(
        HttpClient
    ),
    record_sources: new RecordSourcesAPIClient(HttpClient),
    circRule: new CircRuleAPIClient(HttpClient),
};

export default APIClient;
