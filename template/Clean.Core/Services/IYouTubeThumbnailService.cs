using System.Threading;
using System.Threading.Tasks;

namespace Clean.Core.Services;

/// <summary>
/// Finds the best thumbnail YouTube has for a video, so a page can render it first time rather
/// than trying each size in the browser.
/// </summary>
public interface IYouTubeThumbnailService
{
    /// <summary>
    /// Gets the largest thumbnail that exists for the video: <c>maxresdefault</c> (1280 x 720) or
    /// <c>sddefault</c> (640 x 480) when YouTube has one, otherwise <c>hqdefault</c> (480 x 360),
    /// which every video has.
    /// </summary>
    /// <param name="videoId">The 11 character YouTube video id.</param>
    /// <param name="cancellationToken">Cancels the check with YouTube.</param>
    /// <returns>The thumbnail, or <c>null</c> when <paramref name="videoId"/> is not a valid YouTube video id.</returns>
    Task<YouTubeThumbnail?> GetThumbnailAsync(string? videoId, CancellationToken cancellationToken = default);
}

/// <summary>A YouTube thumbnail image and its size in pixels.</summary>
/// <param name="Url">The absolute URL of the image on i.ytimg.com.</param>
/// <param name="Width">The image width in pixels.</param>
/// <param name="Height">The image height in pixels.</param>
public sealed record YouTubeThumbnail(string Url, int Width, int Height);
