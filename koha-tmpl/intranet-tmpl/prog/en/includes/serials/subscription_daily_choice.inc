[% daily_choice = [ {name => 'monday', value => 1}, {name => 'tuesday', value => 2}, {name => 'wednesday', value => 3}, {name => 'thursday', value => 4}, {name => 'friday', value => 5}, {name => 'saturday', value => 6}, {name => 'sunday', value => 7} ] %]

[% BLOCK days %]
    [% SWITCH d %]
    [% CASE 'monday' %]
        Monday
    [% CASE 'tuesday' %]
        Tuesday
    [% CASE 'wednesday' %]
        Wednesday
    [% CASE 'thursday' %]
        Thursday
    [% CASE 'friday' %]
        Friday
    [% CASE 'saturday' %]
        Saturday
    [% CASE 'sunday' %]
        Sunday
    [% END %]
[% END %]

[% FOREACH day IN daily_choice %]
    <span class="text-nowrap me-3">
        [% IF permanent_irreg.grep( '^' _ day.value _ '$' ).size %]
            <input type="checkbox" name="permanent_irregularity" id="[% day.name | html %]" data-dow="[% day.value | html %]" value="[% day.value | html %]" class="skip" checked="checked" />
        [% ELSE %]
            <input type="checkbox" name="permanent_irregularity" id="[% day.name | html %]" data-dow="[% day.value | html %]" value="[% day.value | html %]" class="skip" />
        [% END %]
        <input type="hidden" name="offered_permanent" value="[% day.value | html %]" />
        <label for="[% day.name | html %]" class="inline text-nowrap">[% PROCESS days d=day.name %]</label>
    </span>
[% END %]
<p>
    <em>Check days in the above list in order to keep them unpublished throughout upcoming renewals (permanent irregularities).</em>
</p>
<p>
    <em>Or check days in the "Not published" column below to set unpublished days for this subscription only.</em>
</p>
