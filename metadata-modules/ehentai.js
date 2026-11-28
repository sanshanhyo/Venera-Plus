(function () {
  'use strict';

  const invalidResponse = 'Invalid E-Hentai metadata response.';

  function error(message) {
    return { error: message };
  }

  function text(value) {
    return typeof value === 'string' || typeof value === 'number'
      ? String(value).trim()
      : '';
  }

  function decodedText(value) {
    return MetadataHost.decodeEntities(text(value)).replace(/\s+/g, ' ').trim();
  }

  function positiveInteger(value) {
    const digits = text(value);
    if (!/^\+?[0-9]+$/.test(digits)) return null;
    const normalized = digits.replace(/^\+/, '').replace(/^0+/, '');
    return normalized || null;
  }

  function addTag(tags, namespace, value) {
    const key = namespace.trim();
    const normalized = value.trim();
    if (!key || !normalized) return;
    if (!Object.prototype.hasOwnProperty.call(tags, key)) tags[key] = [];
    if (!tags[key].includes(normalized)) tags[key].push(normalized);
  }

  function buildRequest(input) {
    if (input.operation === 'probe') {
      return {
        method: 'POST',
        url: input.config.ehApiUrl,
        body: '{"method":"gdata","gidlist":[],"namespace":1}',
      };
    }

    const reference = input.reference;
    if (input.operation !== 'fetch' ||
        !reference ||
        !/^[1-9][0-9]{0,17}$/.test(reference.id) ||
        !/^[a-f0-9]{10}$/.test(reference.token)) {
      return error(invalidResponse);
    }

    // The host validates this decimal ID before it becomes a JSON number.
    // Keeping its digits avoids rounding IDs above JavaScript's safe range.
    return {
      method: 'POST',
      url: input.config.ehApiUrl,
      body: '{"method":"gdata","gidlist":[[' + reference.id + ',' +
        JSON.stringify(reference.token) + ']],"namespace":1}',
    };
  }

  function parseResponse(input) {
    let decoded;
    try {
      decoded = MetadataHost.decodeJson(input.text);
    } catch (_) {
      return error(invalidResponse);
    }

    if (input.operation === 'probe') {
      return decoded &&
        !Array.isArray(decoded) &&
        decoded.error === 'gdata request needs a gidlist'
        ? { connected: true }
        : error(invalidResponse);
    }

    if (input.operation !== 'fetch' ||
        !decoded ||
        !Array.isArray(decoded.gmetadata) ||
        decoded.gmetadata.length !== 1) {
      return error(invalidResponse);
    }
    const entry = decoded.gmetadata[0];
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      return error(invalidResponse);
    }
    if (entry.error !== null && entry.error !== undefined) {
      return error(
        'E-Hentai could not return this gallery. Check the link and access rights.'
      );
    }
    const reference = input.reference;
    if (!reference ||
        text(entry.gid) !== reference.id ||
        text(entry.token).toLowerCase() !== reference.token) {
      return error('E-Hentai returned a different gallery.');
    }

    const title = decodedText(entry.title);
    if (!title) return error('E-Hentai returned no gallery title.');

    const tags = Object.create(null);
    if (Array.isArray(entry.tags)) {
      for (const tag of entry.tags) {
        if (typeof tag !== 'string') continue;
        const separator = tag.indexOf(':');
        const namespace = separator < 0 ? 'other' : tag.slice(0, separator);
        const value = separator < 0 ? tag : tag.slice(separator + 1);
        addTag(tags, namespace, decodedText(value));
      }
    }

    return {
      title: title,
      authors: tags.artist || [],
      tags: tags,
      description: '',
      coverUrl: text(entry.thumb) || null,
      pageCount: positiveInteger(entry.filecount),
    };
  }

  globalThis.MetadataModule = {
    buildRequest: buildRequest,
    parseResponse: parseResponse,
  };
}());
