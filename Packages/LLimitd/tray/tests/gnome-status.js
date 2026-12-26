// Run with gjs -m.
import {quotaView} from '../gnome/status.js';

function check(value, message) {
    if (!value)
        throw new Error(message);
}

const example = {
    percentage: 0,
    estimated: true,
    tooltip: 'Updated 5 min ago\nOther fields',
    accounts: [{
        name: '<Example>\nWork',
        stale: true,
        failed: true,
        error: 'do not display',
        metrics: [
            {label: 'Weekly', remainingPercent: 0, estimated: true, resetSeconds: 90120},
            {label: 'Session', remainingPercent: 77, resetSeconds: 5},
            {label: 'Daily', unlimited: true, resetSeconds: 5},
            {label: 'Credits', remainingAmount: 0},
            {label: 'Balance', usageLine: '$12.34 left'},
            {label: 'Unavailable', resetSeconds: -1},
        ],
    }, {provider: 'Other', metrics: []}],
};
const view = quotaView(example);
const [first, second] = view.accounts;
check(view.panel === '≈0%!' && view.subtitle === 'Updated 5 min ago', 'Estimated zero, age and warning');
check(first.name === '<Example> Work', 'Plain text account title');
check(first.notes.includes('Last known quota') && !JSON.stringify(view).includes('do not display'), 'Stale data');
check(second.notes.includes('No limits reported'), 'Account without metrics');
const [weekly, session, unlimited, credits, balance, missing] = first.metrics;
check(weekly.value === '≈0%' && weekly.reset === 'Resets in 1d 1h 2m', 'Weekly window');
check(session.value === '77%' && session.reset === 'Resets in 1m', 'Short window');
check(unlimited.value === 'Unlimited' && !unlimited.reset, 'Unlimited');
check(credits.value === '0' && balance.value === '$12.34 left', 'Amount-only balances');
check(missing.value === 'No data' && missing.reset === 'Reset due', 'Missing amount');
const empty = quotaView({accounts: []});
check(!empty.panel && empty.subtitle.includes('Accounts'), 'Empty snapshot');
check(quotaView({class: 'error', accounts: []}).panel === '!', 'Error with no accounts');
let rejected = false;
try {
    quotaView({});
} catch {
    rejected = true;
}
check(rejected, 'Malformed snapshot');
