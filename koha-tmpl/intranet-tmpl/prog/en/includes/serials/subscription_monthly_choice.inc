[% monthly_choice = [ {name => 'january', value => 1}, {name => 'february', value => 2}, {name => 'march', value => 3}, {name => 'april', value => 4}, {name => 'may', value => 5}, {name => 'june', value => 6}, {name => 'july', value => 7}, {name => 'august', value => 8}, {name => 'september', value => 9}, {name => 'october', value => 10}, {name => 'november', value => 11}, {name => 'december', value =>12} ] %]

[% BLOCK months %]
    [% SWITCH m %]
    [% CASE 'january' %]
        January
    [% CASE 'february' %]
        February
    [% CASE 'march' %]
        March
    [% CASE 'april' %]
        April
    [% CASE 'may' %]
        May
    [% CASE 'june' %]
        June
    [% CASE 'july' %]
        July
    [% CASE 'august' %]
        August
    [% CASE 'september' %]
        September
    [% CASE 'october' %]
        October
    [% CASE 'november' %]
        November
    [% CASE 'december' %]
        December
    [% END %]
[% END %]

[% FOREACH month IN monthly_choice %]
    <span class="text-nowrap me-3">
        [% IF permanent_irreg.grep( '^' _ month.value _ '$' ).size %]
            <input type="checkbox" name="permanent_irregularity" id="[% month.name | html %]" data-dow="[% month.value | html %]" value="[% month.value | html %]" class="skip" checked="checked" />
        [% ELSE %]
            <input type="checkbox" name="permanent_irregularity" id="[% month.name | html %]" data-dow="[% month.value | html %]" value="[% month.value | html %]" class="skip" />
        [% END %]
        <input type="hidden" name="offered_permanent" value="[% month.value | html %]" />
        <label for="[% month.name | html %]" class="inline text-nowrap">[% PROCESS months m=month.name %]</label>
    </span>
[% END %]
<p>
    <em>Check months in the above list in order to keep them unpublished throughout upcoming renewals (permanent irregularities).</em>
</p>
<p>
    <em>Or check months in the "Not published" column below to set unpublished months for this subscription only.</em>
</p>
