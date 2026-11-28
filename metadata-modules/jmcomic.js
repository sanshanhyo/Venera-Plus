/*
 * HTML field selectors, static Base64 wrapper and album-cover format are
 * adapted from JMComic-Crawler-Python v2.7.10.
 * https://github.com/hect0x7/JMComic-Crawler-Python/tree/v2.7.10
 *
 * MIT License
 *
 * Copyright (c) 2023 hect0x7
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
(function () {
  'use strict';

  const invalidResponse = 'Invalid JMComic metadata response.';
  const unavailablePage =
    'JMComic returned an unavailable page or an unexpected comic.';
  const invalidWebsite =
    'The metadata source returned an invalid website response.';

  function error(message) {
    return { error: message };
  }

  function normalizedText(value) {
    return value.replace(/\s+/g, ' ').trim();
  }

  function origin(value) {
    return value.replace(/\/$/, '');
  }

  function selectTexts(document, selector) {
    return MetadataHost.selectHtml(document, selector).map(function (element) {
      return element.text;
    });
  }

  function uniqueLinks(document, selector) {
    const values = [];
    for (const value of selectTexts(document, selector)) {
      const normalized = normalizedText(value);
      if (normalized && !values.includes(normalized)) values.push(normalized);
    }
    return values;
  }

  function positiveInteger(value) {
    if (typeof value !== 'string' || !/^[0-9]+$/.test(value)) return null;
    const normalized = value.replace(/^0+/, '');
    return normalized || null;
  }

  function buildRequest(input) {
    if (input.operation === 'probe') {
      return {
        method: 'GET',
        url: origin(input.config.jmBaseUrl) + '/',
        referer: origin(input.config.jmBaseUrl),
      };
    }

    const reference = input.reference;
    if (input.operation !== 'fetch' ||
        !reference ||
        !/^[1-9][0-9]{0,17}$/.test(reference.id)) {
      return error(invalidResponse);
    }
    return {
      method: 'GET',
      url: reference.sourceUrl,
      referer: origin(input.config.jmBaseUrl),
    };
  }

  function parseResponse(input) {
    const text = input.text;
    if (input.operation === 'probe') {
      const body = selectTexts(text, 'body')[0] || '';
      if (!body.trim() ||
          !/<(?:html|body|head)\b/i.test(text) ||
          MetadataHost.selectHtml(
            text, '#challenge-form, #cf-challenge-running'
          ).length !== 0) {
        return error(invalidWebsite);
      }
      return { connected: true };
    }

    if (input.operation !== 'fetch') return error(invalidResponse);

    let document = text;
    const wrapped = /const\s+html\s*=\s*base64DecodeUtf8\("([A-Za-z0-9+/=\r\n]+)"\)/
      .exec(document);
    if (wrapped) {
      try {
        document = MetadataHost.decodeBase64(wrapped[1].replace(/\s/g, ''));
      } catch (_) {
        return error(invalidResponse);
      }
    }

    let id = null;
    for (const value of selectTexts(document, 'span.number')) {
      const match = /(?:：|:)\s*JM([1-9][0-9]*)\b/i.exec(value);
      if (match) {
        id = match[1];
        break;
      }
    }
    const reference = input.reference;
    const title = normalizedText(selectTexts(document, '#book-name')[0] || '');
    if (!reference || id !== reference.id || !title) {
      return error(unavailablePage);
    }

    const authors = uniqueLinks(
      document, 'span[itemprop="author"][data-type="author"] a'
    );
    const tags = Object.create(null);
    const tagGroups = [
      ['span[itemprop="genre"][data-type="tags"] a', 'tags'],
      ['span[itemprop="author"][data-type="works"] a', 'series'],
      ['span[itemprop="author"][data-type="actor"] a', 'character'],
    ];
    for (const group of tagGroups) {
      const values = uniqueLinks(document, group[0]);
      if (values.length !== 0) tags[group[1]] = values;
    }

    let description = '';
    for (const value of selectTexts(document, 'h2')) {
      const match = /[叙敘]述\s*[：:]\s*([\s\S]*)/.exec(value);
      if (match) {
        description = normalizedText(match[1]);
        break;
      }
    }

    let pageCount = null;
    for (const value of selectTexts(document, 'span.pagecount')) {
      const match = /[:：]\s*([0-9]+)/.exec(value);
      if (match) {
        pageCount = positiveInteger(match[1]);
        break;
      }
    }

    return {
      title: title,
      authors: authors,
      tags: tags,
      description: description,
      pageCount: pageCount,
      coverUrl: origin(input.config.jmCoverBaseUrl) +
        '/media/albums/' + reference.id + '.jpg',
    };
  }

  globalThis.MetadataModule = {
    buildRequest: buildRequest,
    parseResponse: parseResponse,
  };
}());
