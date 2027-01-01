// Pair each actual XCTest with the independent export check from this run.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

function summarize(tests, checks, family, ids, buildExit = 0, validationExit = 0) {
    assert.equal(checks.family, family);
    assert.equal(ids.length, 2);
    assert.deepEqual(checks.results.map(row => row.id), ids);
    const cases = [];
    function visit(node) {
        if (node.nodeType === 'Test Case') cases.push(node);
        else node.children?.forEach(visit);
    }
    tests.testNodes.forEach(visit);
    const rows = checks.results.map(row => {
        const name = 'test_' + row.id.replaceAll('-', '_');
        const matches = cases.filter(c => c.name.replace(/\(\)$/, '') === name);
        const item = matches.length === 1 ? matches[0] : null;
        const duration = Number.isFinite(item?.durationInSeconds)
            ? item.durationInSeconds.toFixed(1) + ' s' : item?.duration ?? 'Unknown';
        return {id: row.id, xctest: item?.result ?? 'Missing or duplicate', duration, validation: row.status};
    });
    const errors = [];
    if (buildExit !== 0) errors.push('xcodebuild failed (exit ' + buildExit + ').');
    if (validationExit !== 0) errors.push('Export validation failed (exit ' + validationExit + ').');
    if (cases.length !== ids.length) errors.push('Expected two XCTest cases, found ' + cases.length + '.');
    const passed = !errors.length && rows.every(row => row.xctest === 'Passed' && row.validation === 'Passed');
    return {rows, passed, errors};
}

module.exports = {summarize};
if (require.main === module) {
    const [directory, family, round, elapsed, buildExit, validationExit, ...ids] = process.argv.slice(2);
    const read = file => JSON.parse(fs.readFileSync(path.join(directory, file), 'utf8'));
    const {rows, passed, errors} = summarize(read('tests.json'), read('smogon-cores.json'),
        family, ids, Number(buildExit), Number(validationExit));
    const summary = [
        '### Extended round ' + round + ' on ' + family + (passed ? ' · Passed' : ' · Failed'),
        ...errors,
        '', '| Fixture | XCTest | UI time | Showdown export |', '|---|---|---|---|',
        ...rows.map(row => `| ${row.id} | ${row.xctest} | ${row.duration} | ${row.validation} |`),
        '', 'Total xcodebuild time including build and launch was ' + elapsed + ' seconds.',
        process.env.POKELYTICS_SETUP_SECONDS ? 'CI setup before xcodebuild took ' + process.env.POKELYTICS_SETUP_SECONDS + ' seconds.' : '', ''
    ].join('\n');
    fs.writeFileSync(path.join(directory, 'extended-cores.md'), summary);
    if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, summary);
    console.log(summary);
    if (!passed) process.exitCode = 1;
}
