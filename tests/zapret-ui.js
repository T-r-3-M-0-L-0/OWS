'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

function element(tag, attrs, content) {
    return {
        tag,
        children: Array.isArray(content) ? content : [content],
        textContent: '',
        hidden: Object.hasOwn(attrs || {}, 'hidden'),
        events: Object.create(null),
        addEventListener(name, callback) { this.events[name] = callback; },
        replaceChildren(...children) { this.children = children; }
    };
}

function findButton(node, label) {
    if (!node || !node.children) return null;
    if (node.tag === 'button' && node.children[0] === label) return node;
    for (const child of node.children) {
        const match = findButton(child, label);
        if (match) return match;
    }
    return null;
}

async function test() {
    const calls = [];
    const outputRequests = [];
    const confirmations = [];
    const observers = new Map();
    let installed = false;
    let referenceUiAvailable = false;
    const vpnSwitch = element('label', {}, 'Не трогать трафик VPN');
    let switchOpened = 0;
    const rpc = {
        declare({ method }) {
            switch (method) {
            case 'zapret_module_info':
                return async id => ({ id, arch: 'aarch64_cortex-a53', format: 'apk', installed,
                    native_view: installed ? 'view.zapret2.loader' : '', reference_ui_available: referenceUiAvailable });
            case 'zapret_module_action':
                return async (id, action) => {
                    calls.push([id, action]);
                    return { job: String(calls.length) };
                };
            case 'job_output':
                return async id => {
                    outputRequests.push(id);
                    return { output: 'Routerich' };
                };
            default:
                return async () => ({});
            }
        }
    };
    const systemTemplates = {
        vpnCompatibility(_followJob, useSwitch) {
            assert.equal(useSwitch, true);
            return { content: vpnSwitch, activate() { switchOpened++; } };
        }
    };
    const owsUI = {
        checked(value) { return value; },
        button(label, click, disabled) {
            return Object.assign(element('button', {}, label), { click, disabled });
        }
    };
    Object.defineProperty(String.prototype, 'format', {
        configurable: true,
        value(value) { return this.replace('%s', value); }
    });
    const window = { confirm(text) { confirmations.push(text); return true; } };
    const source = fs.readFileSync(path.join(__dirname, '../luci/ows-zapret.js'), 'utf8');
    const module = new Function('baseclass', 'rpc', 'nativeView', 'owsUI', 'systemTemplates', 'window', 'E', '_', source)(
        { extend: value => value }, rpc, { tab: value => value }, owsUI, systemTemplates, window, element, value => value
    );

    const followJob = (id, observer) => { observers.set(id, observer); };
    const settled = () => new Promise(resolve => setImmediate(resolve));
    const second = module.init('zapret2', followJob);
    await second.refresh();
    const button = findButton(second.status, 'Установить Zapret2');
    assert.ok(button && !button.disabled);
    button.click();
    await settled();
    assert.deepEqual(calls, [['zapret2', 'install-latest']]);
    assert.match(confirmations[0], /Zapret2/);

    observers.get('1')({ job: '1', kind: 'zapret-module', action: 'zapret:install-latest', phase: 'operation_failed' });
    assert.deepEqual(outputRequests, []);
    assert.match(second.feedback.children[0].textContent, /Zapret2 · 1 · Команда задания/);

    let completed = false;
    assert.equal(second.install(() => { completed = true; }), true);
    await settled();
    assert.deepEqual(calls[1], ['zapret2', 'install-latest']);
    observers.get('2')({ job: '2', kind: 'zapret-module', action: 'zapret2:install-latest', phase: 'done' });
    await settled();
    assert.deepEqual(outputRequests, ['2']);
    assert.equal(second.feedback.children[1].textContent, 'Routerich');
    assert.equal(completed, true);
    assert.equal(switchOpened, 0);

    installed = true;
    referenceUiAvailable = true;
    await second.refresh();
    assert.ok(findButton(second.status, 'Подключить интерфейс из OWS'));
    assert.equal(findButton(second.status, 'Завершить установку Zapret2'), null);
    assert.equal(second.status.children.at(-1).children[0], vpnSwitch);
    assert.equal(switchOpened, 1);
    await module.init('zapret', followJob).refresh();
    assert.equal(switchOpened, 1);

    const templatesSource = fs.readFileSync(path.join(__dirname, '../luci/ows-system-templates.js'), 'utf8');
    const templates = new Function('baseclass', 'serviceView', '_', templatesSource)(
        { extend: value => value }, { tab: (_entry, _job, descriptor) => descriptor }, value => value
    );
    const switchTemplate = templates.vpnCompatibility(followJob, true);
    const systemTemplate = templates.vpnCompatibility(followJob);
    assert.equal(switchTemplate.toggle.label, 'Не трогать трафик VPN');
    assert.equal(switchTemplate.statusMethod, systemTemplate.statusMethod);
    assert.equal(switchTemplate.actionMethod, systemTemplate.actionMethod);
    for (const mode of ['on', 'off']) {
        const state = switchTemplate.select({ network: { vpn: mode } });
        assert.equal(switchTemplate.toggle.value(state), mode === 'on');
        assert.equal(switchTemplate.toggle.action(mode === 'on'), 'net:vpn:' + mode);
    }

    let network;
    const writes = [];
    const serviceRpc = {
        declare({ method }) {
            if (method === 'system_info') return async () => {
                if (!network) throw new Error('RPC недоступен');
                return { network, control: { ready: true } };
            };
            assert.equal(method, 'system_action');
            return async action => {
                writes.push(action);
                network.vpn = action === 'net:vpn:on' ? 'on' : 'off';
                return { job: '1' };
            };
        }
    };
    const serviceSource = fs.readFileSync(path.join(__dirname, '../luci/ows-service.js'), 'utf8');
    const service = new Function('baseclass', 'rpc', 'owsUI', 'E', '_', serviceSource)(
        { extend: value => value }, serviceRpc, Object.assign({}, owsUI, {
            feedback: () => ({ content: element('p'), start() {}, show() {} }),
            details: () => [],
            job: request => request,
            showResult() {}
        }), element, value => value
    ).tab({ id: 'vpn-zapret-compatibility' }, followJob, switchTemplate);
    const checkbox = () => service.content[2].children[0].children[0];
    assert.equal(checkbox().disabled, true);
    await service.activate();
    assert.equal(checkbox().disabled, true);
    assert.deepEqual(writes, []);

    network = { managed: true, vpn: 'on' };
    await service.activate();
    assert.equal(checkbox().disabled, false);
    assert.equal(checkbox().checked, true);
    checkbox().checked = false;
    checkbox().events.change();
    await settled();
    assert.deepEqual(writes, ['net:vpn:off']);
    assert.equal(checkbox().checked, false);
}

test().catch(error => {
    console.error(error);
    process.exitCode = 1;
});
