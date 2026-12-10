<template>
    <div v-if="visible">
        <div
            ref="modalEl"
            class="modal d-block"
            tabindex="-1"
            role="dialog"
            aria-modal="true"
            aria-labelledby="bound-with-modal-label"
        >
            <div class="modal-dialog modal-lg" role="document">
                <div class="modal-content">
                    <div class="modal-header">
                        <h1
                            v-if="unlinking"
                            class="modal-title"
                            id="bound-with-modal-label"
                        >
                            {{ $__("Remove bound-with link") }}
                        </h1>
                        <h1
                            v-else-if="managing"
                            class="modal-title"
                            id="bound-with-modal-label"
                        >
                            {{ $__("Bound-with links") }}
                        </h1>
                        <h1
                            v-else
                            class="modal-title"
                            id="bound-with-modal-label"
                        >
                            {{ $__("Bound-with records") }}
                        </h1>
                        <button
                            type="button"
                            class="btn-close"
                            :aria-label="$__('Close')"
                            @click="close"
                        ></button>
                    </div>
                    <div class="modal-body">
                        <div v-if="error" class="alert alert-warning">
                            {{ error }}
                        </div>

                        <template v-if="unlinking">
                            <p>
                                {{
                                    $__(
                                        "Are you sure you want to remove the bound-with link between item %s and %s?"
                                    ).format(
                                        item.external_id,
                                        biblioTitle(unlinking)
                                    )
                                }}
                            </p>
                            <div
                                v-if="holdsWarning"
                                class="alert alert-warning"
                            >
                                {{
                                    $__(
                                        "Holds exist for this item on the linked record. Removing the link will strand them. Cancel the holds first, or remove the link anyway."
                                    )
                                }}
                            </div>
                        </template>

                        <template v-else-if="mode == 'barcode'">
                            <p>
                                {{
                                    $__(
                                        "Enter the barcode of the item to bind to this record. The item record stays where it is, only a link is added."
                                    )
                                }}
                            </p>
                            <div class="form-group">
                                <label for="bound-with-barcode"
                                    >{{ $__("Item barcode:") }}
                                </label>
                                <input
                                    id="bound-with-barcode"
                                    v-model.trim="barcode"
                                    type="text"
                                    size="30"
                                    @keyup.enter="linkByBarcode"
                                />
                            </div>
                        </template>

                        <template v-else-if="item">
                            <p>
                                {{
                                    $__(
                                        "Item %s. The item record is on this record:"
                                    ).format(item.external_id)
                                }}
                                <a :href="detailLink(item.biblio_id)">{{
                                    item.biblio && item.biblio.title
                                        ? item.biblio.title
                                        : item.biblio_id
                                }}</a>
                            </p>
                            <h2>{{ $__("Bound with") }}</h2>
                            <table
                                v-if="bindingLinks.length"
                                id="bound-with-links-table"
                                class="table"
                            >
                                <thead>
                                    <tr>
                                        <th>{{ $__("Record") }}</th>
                                        <th v-if="managing">&nbsp;</th>
                                    </tr>
                                </thead>
                                <tbody>
                                    <tr
                                        v-for="link in bindingLinks"
                                        :key="link.item_biblio_link_id"
                                    >
                                        <td>
                                            <a
                                                :href="
                                                    detailLink(link.biblio_id)
                                                "
                                                >{{ biblioTitle(link) }}</a
                                            >
                                        </td>
                                        <td v-if="managing">
                                            <button
                                                class="btn btn-default btn-xs"
                                                @click="confirmUnlink(link)"
                                            >
                                                <i class="fa fa-unlink"></i>
                                                {{ $__("Remove link") }}
                                            </button>
                                        </td>
                                    </tr>
                                </tbody>
                            </table>
                            <p v-else>
                                {{
                                    $__(
                                        "This item is not yet bound with any other record."
                                    )
                                }}
                            </p>
                            <template v-if="managing">
                                <h2>{{ $__("Add links") }}</h2>
                                <div class="form-group">
                                    <label for="bound-with-targets"
                                        >{{ $__("Records to link:") }}
                                    </label>
                                    <FormRelationshipSelect
                                        name="targets"
                                        :resource="linkTarget"
                                        :allowMultipleChoices="true"
                                        :serverSearch="true"
                                        :relationshipAPIClient="biblioClient"
                                        relationshipOptionLabelAttr="title"
                                        :searchQueryBuilder="buildBiblioQuery"
                                        :searchPlaceholder="
                                            $__(
                                                'Title, author, ISBN or record number'
                                            )
                                        "
                                    >
                                        <template #option="biblio">
                                            <strong>{{ biblio.title }}</strong>
                                            <template v-if="biblio.author">
                                                / {{ biblio.author }}</template
                                            >
                                            {{
                                                $__(
                                                    "(Record number %s)"
                                                ).format(biblio.biblio_id)
                                            }}
                                        </template>
                                    </FormRelationshipSelect>
                                    <div class="hint">
                                        {{
                                            $__(
                                                "Search by title, author or ISBN, or enter a record number directly"
                                            )
                                        }}
                                    </div>
                                </div>
                            </template>
                        </template>
                    </div>
                    <div class="modal-footer">
                        <template v-if="unlinking">
                            <button
                                v-if="holdsWarning"
                                class="btn btn-danger"
                                :disabled="saving"
                                @click="unlink(true)"
                            >
                                <i class="fa fa-unlink"></i>
                                {{ $__("Remove anyway") }}
                            </button>
                            <button
                                v-else
                                class="btn btn-danger"
                                :disabled="saving"
                                @click="unlink(false)"
                            >
                                <i class="fa fa-unlink"></i>
                                {{ $__("Remove link") }}
                            </button>
                            <button
                                class="btn btn-default"
                                @click="cancelUnlink"
                            >
                                {{ $__("Cancel") }}
                            </button>
                        </template>
                        <template v-else-if="mode == 'barcode'">
                            <button
                                class="btn btn-primary"
                                :disabled="saving || !barcode.length"
                                @click="linkByBarcode"
                            >
                                <i class="fa fa-link"></i>
                                {{ $__("Link item") }}
                            </button>
                            <button class="btn btn-default" @click="close">
                                {{ $__("Close") }}
                            </button>
                        </template>
                        <template v-else>
                            <button
                                v-if="managing"
                                class="btn btn-primary"
                                :disabled="saving || !linkTarget.targets.length"
                                @click="addLinks"
                            >
                                <i class="fa fa-link"></i>
                                {{ $__("Link") }}
                            </button>
                            <button class="btn btn-default" @click="close">
                                {{ $__("Close") }}
                            </button>
                        </template>
                    </div>
                </div>
            </div>
        </div>
        <div class="modal-backdrop fade show"></div>
    </div>
</template>

<script>
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from "vue";
import { $__ } from "@koha-vue/i18n";
import { APIClient } from "../../fetch/api-client.js";
import FormRelationshipSelect from "../FormRelationshipSelect.vue";
import "vue-select/dist/vue-select.css";

// The island has no Pinia store, so the requests must not mark the page as
// submitting. The modal shows the errors itself, not the page-level dialog.
const QUIET = {
    mark_submitting: false,
    config: { suppressDefaultErrorDialog: true },
};

export default {
    components: { FormRelationshipSelect },
    props: {
        biblionumber: String,
        canManage: String,
    },
    setup(props) {
        const biblioClient = APIClient.biblio.biblios;
        const itemClient = APIClient.item.items;
        const linkClient = APIClient.biblio.item_biblio_links;

        const manageAllowed = computed(() => props.canManage == "1");

        const visible = ref(false);
        const mode = ref("item");
        const managing = ref(false);
        const item = ref(null);
        const barcode = ref("");
        const linkTarget = ref({ targets: [] });
        const unlinking = ref(null);
        const holdsWarning = ref(false);
        const saving = ref(false);
        const error = ref(null);
        const modalEl = ref(null);
        // The element that had the focus before the modal opened
        let opener = null;

        // Move the focus into the modal: the barcode field, else the modal
        const focusModal = () =>
            nextTick(() => {
                const el = modalEl.value;
                if (!el) return;
                const target = el.querySelector("#bound-with-barcode") || el;
                target.focus();
            });

        const bindingLinks = computed(() =>
            ((item.value && item.value.biblio_links) || []).filter(
                link => link.link_type == "binding"
            )
        );

        const detailLink = biblioId =>
            `/cgi-bin/koha/catalogue/detail.pl?biblionumber=${biblioId}`;

        const biblioTitle = link =>
            link.biblio && link.biblio.title
                ? link.biblio.title
                : link.biblio_id;

        const excludedBiblioIds = computed(() => [
            ...(item.value ? [item.value.biblio_id] : []),
            ...bindingLinks.value.map(link => link.biblio_id),
            ...linkTarget.value.targets.map(target => target.biblio_id),
        ]);

        const buildBiblioQuery = term => {
            const clauses = [
                { "me.title": { "-like": `%${term}%` } },
                { "me.author": { "-like": `%${term}%` } },
            ];
            if (/^\d+$/.test(term))
                clauses.push({ "me.biblio_id": Number(term) });
            const isbn = term.replace(/[\s-]/g, "");
            if (/^\d{9}[\dXx]$/.test(isbn) || /^\d{13}$/.test(isbn))
                clauses.push({ isbn: { "-like": `%${isbn}%` } });
            return {
                "-and": [
                    { "-or": clauses },
                    { "me.biblio_id": { "-not_in": excludedBiblioIds.value } },
                ],
            };
        };

        const reset = () => {
            managing.value = false;
            item.value = null;
            barcode.value = "";
            linkTarget.value = { targets: [] };
            unlinking.value = null;
            holdsWarning.value = false;
            saving.value = false;
            error.value = null;
        };

        const onOpen = event => {
            reset();
            if (event.detail && event.detail.item) {
                item.value = event.detail.item;
                mode.value = "item";
                managing.value = !!(event.detail.manage && manageAllowed.value);
            } else {
                // Barcode mode adds a link, so it needs the manage permission
                if (!manageAllowed.value) return;
                mode.value = "barcode";
                managing.value = true;
            }
            opener = document.activeElement;
            visible.value = true;
            focusModal();
        };

        const close = () => {
            visible.value = false;
            // The holdings table can redraw, so the opener can be gone
            if (opener && document.contains(opener)) opener.focus();
            opener = null;
        };

        const postLink = (biblioId, itemId) =>
            linkClient.create(
                biblioId,
                { item_id: itemId, link_type: "binding" },
                QUIET
            );

        const linkByBarcode = async () => {
            if (!barcode.value.length || saving.value) return;
            saving.value = true;
            error.value = null;
            const found = await itemClient
                // A q filter is an exact match. An external_id query
                // parameter defaults to a LIKE search.
                .getAll({ external_id: barcode.value }, { _per_page: 1 })
                .catch(() => []);
            if (!found.length) {
                error.value = $__("No item found with this barcode");
                saving.value = false;
                return;
            }
            try {
                await postLink(props.biblionumber, found[0].item_id);
                window.location.reload();
            } catch (err) {
                error.value = err.message;
                saving.value = false;
            }
        };

        const addLinks = async () => {
            const targets = linkTarget.value.targets;
            if (!targets.length || saving.value) return;
            saving.value = true;
            error.value = null;
            const failures = [];
            const remaining = [];
            for (const target of targets) {
                try {
                    await postLink(target.biblio_id, item.value.item_id);
                } catch (err) {
                    failures.push(`${target.title}: ${err.message}`);
                    remaining.push(target);
                }
            }
            if (failures.length) {
                linkTarget.value = { targets: remaining };
                error.value = failures.join("; ");
                saving.value = false;
            } else {
                window.location.reload();
            }
        };

        const confirmUnlink = link => {
            error.value = null;
            holdsWarning.value = false;
            unlinking.value = link;
            // The button that was clicked is no longer in the modal
            focusModal();
        };

        const cancelUnlink = () => {
            unlinking.value = null;
            holdsWarning.value = false;
            error.value = null;
            focusModal();
        };

        // Keep the keyboard focus inside the modal while it is open
        const onDocumentFocusin = e => {
            const el = modalEl.value;
            if (!visible.value || !el || el.contains(e.target)) return;
            el.focus();
        };

        // Escape does what Cancel does in the confirm step, else it closes
        // the modal. An open vue-select closes its own list on Escape and
        // does not stop the event, so ignore the event there. vue-select
        // also removes the focus from its field, so put it on the modal.
        const onDocumentKeydown = e => {
            if (e.key !== "Escape" || !visible.value || saving.value) return;
            if (e.target.closest && e.target.closest(".vs--open")) {
                nextTick(() => {
                    if (document.activeElement === document.body) focusModal();
                });
                return;
            }
            if (unlinking.value) {
                cancelUnlink();
            } else {
                close();
            }
        };

        const unlink = async force => {
            if (saving.value) return;
            saving.value = true;
            error.value = null;
            try {
                await linkClient.delete(
                    unlinking.value.biblio_id,
                    unlinking.value.item_biblio_link_id,
                    { force, ...QUIET }
                );
                window.location.reload();
            } catch (err) {
                if (err.status === 409 && err.code === "holds_exist") {
                    holdsWarning.value = true;
                } else {
                    error.value = err.message;
                }
                saving.value = false;
            }
        };

        onMounted(() => {
            window.addEventListener("bound-with:open", onOpen);
            document.addEventListener("keydown", onDocumentKeydown);
            document.addEventListener("focusin", onDocumentFocusin);
            if (window.location.hash == "#boundwith") {
                onOpen({ detail: {} });
            }
        });
        onBeforeUnmount(() => {
            window.removeEventListener("bound-with:open", onOpen);
            document.removeEventListener("keydown", onDocumentKeydown);
            document.removeEventListener("focusin", onDocumentFocusin);
        });

        return {
            visible,
            mode,
            managing,
            item,
            barcode,
            biblioClient,
            linkTarget,
            buildBiblioQuery,
            unlinking,
            holdsWarning,
            saving,
            error,
            modalEl,
            bindingLinks,
            detailLink,
            biblioTitle,
            onOpen,
            close,
            linkByBarcode,
            addLinks,
            confirmUnlink,
            cancelUnlink,
            unlink,
        };
    },
};
</script>
