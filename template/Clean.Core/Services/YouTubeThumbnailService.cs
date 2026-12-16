using System;
using System.Net;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Extensions.Logging;
using Umbraco.Cms.Core.Cache;
using Umbraco.Extensions;

namespace Clean.Core.Services;

/// <summary>
/// Finds the largest thumbnail YouTube has for a video with HEAD requests to i.ytimg.com, and caches
/// the answer in Umbraco's runtime cache. YouTube only makes <c>maxresdefault</c> for videos uploaded
/// in HD and <c>sddefault</c> for most others; <c>hqdefault</c> exists for every video, so it is the fallback.
/// </summary>
public sealed partial class YouTubeThumbnailService(
    IHttpClientFactory httpClientFactory,
    AppCaches appCaches,
    ILogger<YouTubeThumbnailService> logger) : IYouTubeThumbnailService
{
    /// <summary>The name of the <see cref="HttpClient"/> the service uses, registered in <c>CleanCoreComposer</c>.</summary>
    public const string HttpClientName = "Clean.YouTubeThumbnails";

    /// <summary>How long the check may take before the page falls back to <c>hqdefault</c>.</summary>
    public static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(3);

    private const string CacheKeyPrefix = "Clean.Core.YouTubeThumbnail_";

    // A video's thumbnails rarely change, so a definite answer from YouTube is kept for a week.
    private static readonly TimeSpan AnswerCacheDuration = TimeSpan.FromDays(7);

    // When YouTube could not be reached, use hqdefault for a while and then ask again.
    private static readonly TimeSpan FailureCacheDuration = TimeSpan.FromMinutes(30);

    /// <inheritdoc />
    public async Task<YouTubeThumbnail?> GetThumbnailAsync(string? videoId, CancellationToken cancellationToken = default)
    {
        // The id goes into a URL the server requests, so only accept the characters YouTube uses.
        if (videoId is null || VideoIdPattern().IsMatch(videoId) is false)
        {
            return null;
        }

        var cacheKey = CacheKeyPrefix + videoId;
        if (appCaches.RuntimeCache.GetCacheItem<YouTubeThumbnail>(cacheKey) is { } cached)
        {
            return cached;
        }

        var (thumbnail, definite) = await FindThumbnailAsync(videoId, cancellationToken);
        appCaches.RuntimeCache.InsertCacheItem(cacheKey, () => thumbnail, definite ? AnswerCacheDuration : FailureCacheDuration);
        return thumbnail;
    }

    private async Task<(YouTubeThumbnail Thumbnail, bool Definite)> FindThumbnailAsync(string videoId, CancellationToken cancellationToken)
    {
        var client = httpClientFactory.CreateClient(HttpClientName);

        // Largest first. hqdefault is last because every video has it, so it is never checked.
        foreach (var (name, width, height) in OptionalSizes)
        {
            var thumbnail = new YouTubeThumbnail($"https://i.ytimg.com/vi/{videoId}/{name}.jpg", width, height);
            try
            {
                using var request = new HttpRequestMessage(HttpMethod.Head, thumbnail.Url);
                using var response = await client.SendAsync(request, cancellationToken);

                if (response.IsSuccessStatusCode)
                {
                    return (thumbnail, true);
                }

                if (response.StatusCode != HttpStatusCode.NotFound)
                {
                    logger.LogWarning("YouTube answered {StatusCode} for the {Size} thumbnail of video {VideoId}; using hqdefault for now", (int)response.StatusCode, name, videoId);
                    return (HighQuality(videoId), false);
                }
            }
            catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException && cancellationToken.IsCancellationRequested is false)
            {
                logger.LogWarning(ex, "Could not check the {Size} thumbnail of YouTube video {VideoId}; using hqdefault for now", name, videoId);
                return (HighQuality(videoId), false);
            }
        }

        return (HighQuality(videoId), true);
    }

    private static YouTubeThumbnail HighQuality(string videoId) => new($"https://i.ytimg.com/vi/{videoId}/hqdefault.jpg", 480, 360);

    // The sizes YouTube only makes for some videos: maxresdefault for HD uploads, sddefault for most others.
    private static readonly (string Name, int Width, int Height)[] OptionalSizes =
    [
        ("maxresdefault", 1280, 720),
        ("sddefault", 640, 480),
    ];

    [GeneratedRegex("^[A-Za-z0-9_-]{11}$")]
    private static partial Regex VideoIdPattern();
}
