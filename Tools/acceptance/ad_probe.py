"""Network oracle for the acceptance fixture; a script load event is not proof of delivery."""
import json

AD_URL = 'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js'


class AdProbe:
    def __init__(self):
        self.requests = set()
        self.delivered = False
        self.client_block = False
        self.redirected = False

    def observe(self, event):
        method = event.get('method')
        p = event.get('params', {})
        request_id = p.get('requestId')
        if request_id is None:
            return
        if method == 'Network.requestWillBeSent':
            url = p['request']['url']
            if url == AD_URL:
                self.requests.add(request_id)
            elif request_id in self.requests and 'redirectResponse' in p:
                # The substitute can load successfully without delivering the ad script.
                self.redirected |= url.startswith('chrome-extension://')
        elif request_id in self.requests:
            if method == 'Network.responseReceived':
                response = p['response']
                self.delivered |= response['url'] == AD_URL and 200 <= response['status'] < 300
            elif method == 'Network.loadingFailed':
                self.client_block |= p.get('errorText') == 'net::ERR_BLOCKED_BY_CLIENT'

    def outcome(self, script_event):
        if self.delivered:
            return 'origin-delivered' if script_event == 'load' else 'inconclusive'
        if self.redirected:
            return 'extension-redirect'
        if self.client_block:
            return 'client-blocked'
        return 'inconclusive'


def qualifying_block(baseline, filtered):
    # Boaz's own content blocker can already stop the request before any extension is installed (run 47460842074:
    # before=client-blocked). A redirect to a chrome-extension:// surrogate is the extension's own doing either way.
    if filtered == 'extension-redirect':
        return baseline in ('origin-delivered', 'client-blocked')
    return baseline == 'origin-delivered' and filtered == 'client-blocked'


def request_script(run_page_script):
    # The caller starts Network observation before the script element makes the request.
    return run_page_script(f"""new Promise(resolve => {{
        const s = document.createElement('script');
        const timer = setTimeout(() => resolve(JSON.stringify('timeout')), 8000);
        for (const evt of ['load', 'error'])
            s.addEventListener(evt, () => {{
                clearTimeout(timer);
                resolve(JSON.stringify(evt));
            }}, {{once: true}});
        s.src = {json.dumps(AD_URL)};
        document.head.appendChild(s);
    }})""")
