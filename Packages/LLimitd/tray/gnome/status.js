// The same credential-free snapshot projection as the desktop and tray.
function text(value) {
    return typeof value === 'string' ? value.replace(/\s+/g, ' ').trim() : '';
}

function percent(value, estimated) {
    return Number.isInteger(value) ? (estimated ? '≈' : '') + value + '%' : '';
}

function metricRow(metric) {
    const label = text(metric.label) || text(metric.id) || 'Limit';
    if (metric.unlimited)
        return {label, value: 'Unlimited'};

    const amount = Number.isFinite(metric.remainingAmount) ? String(metric.remainingAmount) : '';
    const value = percent(metric.remainingPercent, metric.estimated) ||
        text(metric.usageLine) || amount || 'No data';
    // resetSeconds is calculated at read time, even for cached snapshots.
    let reset = '';
    if (Number.isFinite(metric.resetSeconds)) {
        if (metric.resetSeconds <= 0) {
            reset = 'Reset due';
        } else {
            const minutes = Math.ceil(metric.resetSeconds / 60);
            const parts = [Math.floor(minutes / 1440) + 'd',
                Math.floor(minutes / 60) % 24 + 'h', minutes % 60 + 'm'];
            reset = 'Resets in ' + parts.filter(part => !part.startsWith('0')).join(' ');
        }
    } else if (text(metric.resetIn)) {
        reset = 'Resets in ' + text(metric.resetIn);
    }
    return {label, value, reset};
}

export function quotaView(status) {
    if (!Array.isArray(status?.accounts))
        throw new Error('Missing quota data');

    const accounts = status.accounts.map(account => {
        const name = text(account.name) || text(account.provider) || 'Account';
        const metrics = account.metrics.map(metricRow);
        const notes = [];
        if (account.failed)
            notes.push('Refresh failed');
        if (account.lastKnown || account.stale)
            notes.push('Last known quota');
        if (text(account.warning))
            notes.push(text(account.warning));
        if (!metrics.length && !account.failed)
            notes.push('No limits reported');
        return {name, metrics, notes};
    });

    const attention = status.class === 'error' ||
        status.accounts.some(account => account.failed || account.stale);
    const summary = percent(status.percentage, status.estimated);
    const updated = text(status.tooltip?.split('\n', 1)[0]);
    return {
        panel: summary + (attention ? '!' : ''),
        subtitle: accounts.length ? updated : status.class === 'error'
            ? 'Refresh failed' : 'No quota yet. Open Accounts to set up tracking.',
        accounts,
    };
}
