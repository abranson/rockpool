/* SPDX-License-Identifier: MPL-2.0 */
(function() {
    const Cu = Components.utils;
    const Ci = Components.interfaces;
    const services = globalThis.Services;
    const registrar = Components.manager.QueryInterface(Ci.nsIComponentRegistrar);
    const policyId = services.uuid.generateUUID();
    const policyName = '@rockpool.org/config-policy/' + policyId + ';1';
    const policy = {
        QueryInterface: ChromeUtils.generateQI([Ci.nsIContentPolicy]),
        shouldLoad: function(uri, info) {
            if (!settings) return Ci.nsIContentPolicy.ACCEPT;
            const context = info.browsingContext;
            const ownContext = content.browsingContext;
            const ours = context && ownContext && context.top.id === ownContext.top.id;
            const fromPage = document && info.triggeringPrincipal &&
                            info.triggeringPrincipal.equals(document.nodePrincipal);
            if (!ours && !fromPage) return Ci.nsIContentPolicy.ACCEPT;
            if (info.externalContentPolicyType === Ci.nsIContentPolicy.TYPE_DOCUMENT)
                return sameUrl(uri.spec) || uri.spec === 'about:blank'
                    ? Ci.nsIContentPolicy.ACCEPT : Ci.nsIContentPolicy.REJECT_REQUEST;
            if (info.externalContentPolicyType === Ci.nsIContentPolicy.TYPE_SUBDOCUMENT ||
                    info.externalContentPolicyType === Ci.nsIContentPolicy.TYPE_OBJECT)
                return Ci.nsIContentPolicy.REJECT_REQUEST;
            if (uri.scheme === 'data') return Ci.nsIContentPolicy.ACCEPT;
            if (uri.scheme !== 'https') return Ci.nsIContentPolicy.REJECT_REQUEST;
            return (settings.domains || []).some(host => uri.host === host || uri.host.endsWith('.' + host))
                ? Ci.nsIContentPolicy.ACCEPT : Ci.nsIContentPolicy.REJECT_REQUEST;
        },
        shouldProcess: function() { return Ci.nsIContentPolicy.ACCEPT; }
    };
    const factory = {
        QueryInterface: ChromeUtils.generateQI([Ci.nsIFactory]),
        createInstance: function(iid) {
            return policy.QueryInterface(iid);
        }
    };
    registrar.registerFactory(policyId, 'Rockpool config policy', policyName, factory);
    services.catMan.addCategoryEntry('content-policy', policyName, policyName, false, true);
    addEventListener('unload', function() {
        services.catMan.deleteCategoryEntry('content-policy', policyName, false);
        registrar.unregisterFactory(policyId, factory);
    });
    let settings = null;
    let document = null;
    let deliver = null;

    function sameUrl(value) {
        if (!settings) return false;
        if (settings.url.startsWith('data:')) {
            try { return decodeURIComponent(value) === decodeURIComponent(settings.url); } catch (_) { return false; }
        }
        return services.io.newURI(value).equals(services.io.newURI(settings.url));
    }
    function current() {
        return settings && document === content.document && content === content.top &&
               sameUrl(content.location.href);
    }
    // Executed in the page's own realm; no privileged Gecko objects enter it.
    function pageBridge() {
        var pending = Object.create(null), next = 0;
        var listeners = {ready: [], message: []};
        function call(method, target, message) {
            return new Promise(function(resolve, reject) {
                var id = ++next;
                pending[id] = {resolve: resolve, reject: reject};
                window.__rockpoolCall(JSON.stringify({id: id, method: method, target: target, message: message}));
            });
        }
        window.__rockpoolReply = function(json) {
            var reply = JSON.parse(json);
            if (reply.event) {
                (listeners[reply.event] || []).slice().forEach(function(fn) { fn(reply.value); });
                return;
            }
            var request = pending[reply.id];
            if (!request) return;
            delete pending[reply.id];
            if (reply.error) request.reject(new Error(reply.error));
            else request.resolve(reply.value);
        };
        window.Pebble = {
            sendMessage: function(target, message) { return call('sendMessage', target, message); },
            targets: function() { return call('targets'); },
            openUrl: function(url) { return call('openUrl', '', url); },
            webSignIn: function(options) {
                return call('webSignIn', '', options).then(function(result) { return result ? result.cookies : null; });
            },
            addEventListener: function(type, fn) {
                if (listeners[type] && typeof fn === 'function') listeners[type].push(fn);
            },
            removeEventListener: function(type, fn) {
                if (listeners[type]) listeners[type] = listeners[type].filter(function(value) { return value !== fn; });
            }
        };
    }
    function install(event) {
        if (!settings || (event.target.document || event.target) !== content.document || !sameUrl(content.location.href)) return;
        document = content.document;
        Cu.exportFunction(function(json) {
            if (!current() || typeof json !== 'string' || json.length > 1048576) return;
            let call;
            try { call = JSON.parse(json); } catch (_) { return; }
            sendAsyncMessage('rockpool:config-call', {session: settings.token, call: call});
        }, content, {defineAs: '__rockpoolCall'});
        const sandbox = Cu.Sandbox(content, {sandboxPrototype: content, wantXrays: false});
        Cu.evalInSandbox('(' + pageBridge.toString() + ')();', sandbox);
        deliver = function(value) {
            if (current()) content.wrappedJSObject.__rockpoolReply(JSON.stringify(value));
        };
    }
    const documentObserver = { observe: function(subject) { install({target: subject}); } };
    services.obs.addObserver(documentObserver, 'document-element-inserted');
    addEventListener('unload', function() { services.obs.removeObserver(documentObserver, 'document-element-inserted'); });
    addEventListener('DOMContentLoaded', function(event) {
        if (event.target === document && deliver) {
            deliver({event: 'ready', value: {target: 'plugin'}});
            sendAsyncMessage('rockpool:config-document-ready', {session: settings.token});
        }
    }, true);
    addMessageListener('rockpool:config-init', function(message) {
        settings = message.data;
        sendAsyncMessage('rockpool:config-ready', {session: settings.token});
    });
    sendAsyncMessage('rockpool:config-loaded', {});
    addMessageListener('rockpool:config-reply', function(message) {
        if (settings && message.data.session === settings.token && deliver) deliver(message.data.reply);
    });
    addMessageListener('rockpool:config-event', function(message) {
        if (settings && message.data.session === settings.token && deliver)
            deliver({event: 'message', value: message.data.value});
    });
})();
