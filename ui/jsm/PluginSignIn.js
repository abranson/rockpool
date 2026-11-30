/* SPDX-License-Identifier: MPL-2.0 */
// Runs in Gecko's parent process. Requests come only from native QML, never a web page.
const services = globalThis.Services;
const Ci = Components.interfaces;

function PluginSignIn() { this.flow = null; }
PluginSignIn.prototype = {
    QueryInterface: ChromeUtils.generateQI([Ci.nsIObserver]),
    reply: function(value) {
        services.obs.notifyObservers(null, 'rockpool:signin-result', JSON.stringify(value));
    },
    clear: function(done) {
        services.clearData.deleteDataFromOriginAttributesPattern({privateBrowsingId: 1}, {
            onDataDeleted: function(failed) {
                const bounce = Ci.nsIClearDataService.CLEAR_BOUNCE_TRACKING_PROTECTION_STATE;
                if (bounce && (failed & bounce)) {
                    try {
                        Components.classes['@mozilla.org/bounce-tracking-protection;1']
                            .getService(Ci.nsIBounceTrackingProtection);
                    } catch (_) {
                        // EmbedLite may not initialise this service. Without a service,
                        // this process cannot have accumulated private bounce state.
                        failed &= ~bounce;
                    }
                }
                done(failed === 0);
            }
        });
    },
    finish: function(value) {
        const flow = this.flow;
        if (!flow || flow.finishing) return;
        flow.finishing = true;
        this.clear(ok => {
            if (this.flow !== flow) return;
            this.flow = null;
            this.reply({id: flow.id, result: ok ? value : null,
                        error: ok ? '' : 'Could not clear sign-in data'});
        });
    },
    check: function() {
        const flow = this.flow;
        if (!flow || !flow.ready || flow.finishing) return;
        const found = Object.create(null);
        for (const cookie of services.cookies.getCookiesFromHost(flow.domain, {privateBrowsingId: 1})) {
            const host = cookie.host.replace(/^\./, '').toLowerCase();
            if ((flow.domain === host || flow.domain.endsWith('.' + host)) && cookie.isSecure &&
                    cookie.originAttributes.privateBrowsingId === 1 && flow.cookies.includes(cookie.name))
                found[cookie.name] = cookie.value;
        }
        if (flow.cookies.every(name => Object.prototype.hasOwnProperty.call(found, name))) {
            flow.ready = false;
            flow.result = {cookies: found};
            this.reply({id: flow.id, captured: true});
        }
    },
    observe: function(subject, topic, data) {
        if (topic === 'app-startup') {
            services.obs.addObserver(this, 'rockpool:signin');
            services.obs.addObserver(this, 'private-cookie-changed');
            return;
        }
        if (topic === 'private-cookie-changed') {
            try { this.check(); } catch (_) { this.finish(null); }
            return;
        }
        let request;
        try { request = JSON.parse(data); } catch (_) { return; }
        if (!request || request.id !== decodeURIComponent(window.location.hash.substring(1))) return;
        if (request.complete) {
            if (this.flow && this.flow.id === request.id && this.flow.result) this.finish(this.flow.result);
            return;
        }
        if (request.cancel) {
            if (this.flow && this.flow.id === request.id) this.finish(null);
            return;
        }
        if (this.flow) {
            this.reply({id: request.id, error: 'Another sign-in is open'});
            return;
        }
        try {
            const uri = services.io.newURI(request.url);
            const domain = request.domain.toLowerCase();
            if (uri.scheme !== 'https' || !/^[a-z0-9.-]+$/.test(domain) ||
                    !(uri.host === domain || uri.host.endsWith('.' + domain)) ||
                    !Array.isArray(request.cookies) || request.cookies.length < 1 || request.cookies.length > 16 ||
                    !request.cookies.every(name => typeof name === 'string' && /^[!#$%&'*+.^_`|~0-9A-Za-z-]{1,200}$/.test(name)))
                throw new Error('Invalid sign-in request');
            const flow = {id: request.id, domain: domain, cookies: request.cookies, ready: false};
            this.flow = flow;
            this.clear(ok => {
                if (this.flow !== flow || flow.finishing) return;
                if (!ok) { this.finish(null); return; }
                flow.ready = true;
                this.reply({id: flow.id, ready: true});
            });
        } catch (_) {
            this.reply({id: request.id, error: 'Invalid sign-in request'});
        }
    }
};
const broker = new PluginSignIn();
broker.observe(null, 'app-startup', null);
window.addEventListener('load', function() {
    broker.reply({id: decodeURIComponent(window.location.hash.substring(1)), hostReady: true});
}, {once: true});
window.addEventListener('unload', function() {
    services.obs.removeObserver(broker, 'rockpool:signin');
    services.obs.removeObserver(broker, 'private-cookie-changed');
    broker.flow = null;
    services.cookies.removeCookiesWithOriginAttributes(JSON.stringify({privateBrowsingId: 1}));
}, {once: true});
