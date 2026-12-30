<div class="row">
    [% FOREACH p IN predictions_loop %]
        <div class="col-md-3">
            [% IF permanent_irreg.grep( '^' _ p.dow _ '$' ).size %]
                <input type="checkbox" name="permanent_irregularity" id="week_[% p.dow | html %]" data-dow="[% p.dow | html %]" value="[% p.dow | html %]" class="skip" checked="checked" />
            [% ELSE %]
                <input type="checkbox" name="permanent_irregularity" id="week_[% p.dow | html %]" data-dow="[% p.dow | html %]" value="[% p.dow | html %]" class="skip" />
            [% END %]
            <input type="hidden" name="offered_permanent" value="[% p.dow | html %]" />
            <label for="week_[% p.dow | html %]" class="inline">Week <b>#[% p.dow | html %]</b> ([% p.publicationdate | $KohaDates %])</label>
        </div>
    [% END %]
</div>
<p>
    <em>Check weeks in the above list in order to keep them unpublished throughout upcoming renewals (permanent irregularities).</em>
</p>
<p>
    <em>Or check weeks in the "Not published" column below to set unpublished weeks for this subscription only.</em>
</p>
