/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

/// What the reader does to a sender's design so it fits the pane and the theme. Like the
/// other reader scripts these run in WebKit's isolated client world, after the mail's
/// own HTML is read. Sender scripts stay disabled.
extension HTMLBodyDocument {
    /// The smallest a wide mail gets. Past this it scrolls sideways.
    static let smallestZoom = 0.4

    /// Fits a mail made for a wider window to the pane, and returns how tall it became.
    ///
    /// `brevFit(cap)` runs on load, when the width changes and before each measurement.
    /// Below `cap` the web view is as tall as the mail, so the mail needs no scroll bar of
    /// its own. Sizes are read from the root element, which is never zoomed itself.
    static let fitToWidth = #"""
    (() => {
        const smallest = \#(smallestZoom), smallestTable = 0.6;
        const root = document.documentElement;
        let wrapped = false;
        // Long addresses and codes wrap instead of making the whole mail small.
        const wrapLongWords = () => {
            if (wrapped) return;
            wrapped = true;
            const nodes = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            const found = [];
            for (let node; (node = nodes.nextNode());) {
                if (/\S{30}/.test(node.data) && !node.parentElement.closest('pre,style,script')) found.push(node.parentElement);
            }
            for (const element of found) element.style.overflowWrap = 'anywhere';
        };
        const excess = element => element.clientWidth ? element.scrollWidth / element.clientWidth : 1;
        const fit = () => {
            const body = document.body;
            body.style.removeProperty('zoom');
            for (const table of globalThis.brevTables ?? []) table.style.removeProperty('zoom');
            if (excess(root) > 1.002) wrapLongWords();
            // Something placed far outside the mail is not a wide mail.
            let zoom = 1;
            if (excess(root) < 5) {
                // Text flows anew in the wider page, so a second look can find it still too wide.
                for (let pass = 0; pass < 3 && zoom > smallest; pass++) {
                    const over = excess(root);
                    if (over <= 1.002) break;
                    zoom = Math.max(smallest, zoom / over);
                    body.style.zoom = zoom;
                }
            }
            for (const table of globalThis.brevTables ?? []) {
                const over = excess(table.parentElement);
                if (over > 1.002 && over <= 1 / smallestTable) table.style.zoom = 1 / over;
            }
            return zoom;
        };
        globalThis.brevFit = cap => {
            const body = document.body;
            root.style.overflowY = 'hidden';
            let zoom = fit();
            const measured = () => zoom === 1 ? body.scrollHeight : Math.max(root.offsetHeight, body.scrollHeight * zoom);
            let height = measured();
            if (height > cap) {
                root.style.overflowY = 'auto';
                zoom = fit();
                height = measured();
            }
            const isTooWide = excess(root) > 1.002;
            // Leave room for the horizontal scroll bar, where it takes any.
            if (isTooWide) height += innerHeight - root.clientHeight;
            return { height: Math.ceil(height), isTooWide };
        };
        let width = innerWidth;
        addEventListener('resize', () => {
            if (innerWidth === width) return;
            width = innerWidth;
            fit();
        });
        fit();
    })();
    """#

    /// Settles what a sender's own `!important` colors leave behind when the mail is shown
    /// in the theme's colors: page backgrounds that draw a box in the pane, white lines, and
    /// text that can't be read against what is behind it. Colored areas stay as they are.
    /// `MessageBodyStyle` sets the `--brev-` colors only in that mode.
    static let settleColors = #"""
    (() => {
        const root = document.documentElement, given = getComputedStyle(root);
        const [line, text, link] = ['line', 'text', 'link'].map(name => given.getPropertyValue('--brev-' + name).trim());
        const color = value => {
            const hex = /^#(..)(..)(..)/.exec(value);
            if (hex) return { r: parseInt(hex[1], 16), g: parseInt(hex[2], 16), b: parseInt(hex[3], 16), a: 1 };
            const rgb = /^rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)$/.exec(value);
            return rgb && { r: +rgb[1], g: +rgb[2], b: +rgb[3], a: rgb[4] === undefined ? 1 : +rgb[4] };
        };
        const light = c => (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 255;
        const isGray = c => Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b) <= 32;
        const themeText = color(text), themeLink = color(link);
        if (!line || !themeText || !document.body) return;
        const pane = light(themeText) > 0.5 ? 0.1 : 0.97;
        const half = root.clientWidth / 2;
        const skipped = new Set(['STYLE', 'SCRIPT', 'TITLE', 'META', 'LINK', 'BR', 'IMG', 'VIDEO', 'CANVAS']);
        // How light the surface behind each element is, or null when a picture makes that unknown.
        const surfaces = new Map();
        // Read everything first. A change in between would make WebKit work out all styles again.
        const changes = [];
        const elements = [root, document.body, ...Array.from(document.body.getElementsByTagName('*')).slice(0, 6000)];
        for (const element of elements) {
            if (skipped.has(element.tagName) || element instanceof SVGElement) continue;
            const style = getComputedStyle(element);
            const behind = surfaces.has(element.parentElement) ? surfaces.get(element.parentElement) : pane;
            let surface = behind;
            const background = color(style.backgroundColor);
            const isLink = element.closest('a[href]') !== null;
            if (style.backgroundImage !== 'none') {
                surface = null;
            } else if (background && background.a > 0.05) {
                const isPage = isGray(background) && !isLink && element.offsetWidth >= half
                    && !element.matches('pre,code,.brev-mail-metadata');
                if (isPage) changes.push([element, 'background-color', 'transparent']);
                else if (behind !== null) surface = background.a * light(background) + (1 - background.a) * behind;
                else if (background.a > 0.9) surface = light(background);
            }
            surfaces.set(element, surface);
            if (behind === pane) {
                for (const side of ['top', 'right', 'bottom', 'left']) {
                    const width = parseFloat(style.getPropertyValue(`border-${side}-width`));
                    if (!width) continue;
                    const border = color(style.getPropertyValue(`border-${side}-color`));
                    if (!border || border.a < 0.05) continue;
                    // The outline a button gets when its background is dropped. This one kept its own.
                    if (surface !== behind && themeLink && light(border) === light(themeLink)) {
                        changes.push([element, `border-${side}-color`, 'transparent']);
                    }
                    if (!isGray(border)) continue;
                    // WebKit shades these in black and white.
                    if (/inset|outset|groove|ridge/.test(style.getPropertyValue(`border-${side}-style`))) {
                        changes.push([element, `border-${side}-style`, 'solid']);
                    }
                    // A wide border in the color of the paper is spacing.
                    const isSpacing = width > 3 && (light(border) > 0.9 || light(border) < 0.1);
                    changes.push([element, `border-${side}-color`, isSpacing ? 'transparent' : line]);
                }
            }
            if (surface === null || parseFloat(style.fontSize) < 4) continue;
            const ink = color(style.color);
            if (!ink || ink.a < 0.5 || Math.abs(light(ink) - surface) >= 0.35) continue;
            if (!Array.from(element.childNodes).some(node => node.nodeType === 3 && node.data.trim())) continue;
            const readable = surface === pane ? (isLink ? link : text) : (surface > 0.5 ? '#111827' : '#ffffff');
            changes.push([element, 'color', readable]);
        }
        for (const [element, property, value] of changes) element.style.setProperty(property, value, 'important');
    })();
    """#
}
