var ExtensionPreprocessingJS = {
    run: function (context) {
        function escape(value) {
            return value.replace(/&/g, "&amp;").replace(/</g, "&lt;")
                .replace(/>/g, "&gt;").replace(/"/g, "&quot;");
        }

        var fields = ["og:title", "og:description", "twitter:title", "twitter:description", "description"];
        var metadata = fields.map(function (name) {
            var element = document.querySelector('meta[property="' + name + '"], meta[name="' + name + '"]');
            var value = element && element.getAttribute("content");
            return value ? '<meta name="' + name + '" content="' + escape(value.slice(0, 3000)) + '">' : "";
        }).join("");
        var scripts = Array.from(document.querySelectorAll('script[type="application/ld+json"]')).slice(0, 12);
        var structured = scripts.map(function (element) {
            var value = element.textContent || "";
            if (value.length > 80000) return "";
            return '<script type="application/ld+json">' + value.replace(/</g, "\\u003c") + "</script>";
        }).join("");
        var container = document.querySelector("article, main, [role=main]");
        var description = document.querySelector("h1");
        var heading = document.title || (description && description.textContent) || "";
        var body = container ? container.innerText : "";
        var page = "<html><head><title>" + escape(heading.slice(0, 2000)) + "</title>" + metadata + structured
            + "</head><body><article>" + escape(body.slice(0, 48000)) + "</article></body></html>";
        context.completionFunction({ url: document.URL, html: page });
    }
};
