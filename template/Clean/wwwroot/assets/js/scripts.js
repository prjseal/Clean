/*!
* Start Bootstrap - Clean Blog v6.0.7 (https://startbootstrap.com/theme/clean-blog)
* Copyright 2013-2021 Start Bootstrap
* Licensed under MIT (https://github.com/StartBootstrap/startbootstrap-clean-blog/blob/master/LICENSE)
*/

// Video Row: the page shows the video's thumbnail as a button, and swaps in YouTube's player
// only when it is pressed, so the page doesn't load YouTube until a visitor wants to watch.
function playYouTubeVideo(player) {
    var iframe = document.createElement("iframe");
    iframe.src = "https://www.youtube-nocookie.com/embed/" + encodeURIComponent(player.dataset.id) + "?autoplay=1&rel=0";
    iframe.title = player.dataset.title || "YouTube video player";
    iframe.allow = "accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share";
    iframe.referrerPolicy = "strict-origin-when-cross-origin";
    iframe.allowFullscreen = true;
    player.replaceChildren(iframe);
    iframe.focus();
}

// Builds the thumbnail button for markup from views older than Clean 19.0.0, which render an
// empty <div class="youtube-player" data-id="...">. Those views can't know which thumbnail sizes
// YouTube has, so this tries the largest first and falls back a size at a time.
function createYouTubeButton(player) {
    var videoId = player.dataset.id;
    var thumbSizes = ["maxresdefault", "sddefault", "hqdefault", "mqdefault", "default"];
    var thumbIndex = 0;
    var showNextSize = function (img) {
        if (thumbIndex + 1 < thumbSizes.length) {
            thumbIndex++;
            img.src = "https://i.ytimg.com/vi/" + encodeURIComponent(videoId) + "/" + thumbSizes[thumbIndex] + ".jpg";
        }
    };

    var button = document.createElement("button");
    button.type = "button";
    button.className = "youtube-player-button";
    button.setAttribute("aria-label", "Play video: " + (player.dataset.title || "YouTube video"));

    var img = document.createElement("img");
    img.alt = "";
    img.loading = "lazy";
    img.decoding = "async";
    // YouTube answers a missing size with an error, or with a 120px wide placeholder image.
    img.onload = function () { if (this.naturalWidth <= 120) { showNextSize(this); } };
    img.onerror = function () { showNextSize(this); };
    img.src = "https://i.ytimg.com/vi/" + encodeURIComponent(videoId) + "/" + thumbSizes[0] + ".jpg";

    var play = document.createElement("span");
    play.className = "play";
    play.setAttribute("aria-hidden", "true");

    button.append(img, play);
    player.appendChild(button);
    return button;
}

function initYouTubeVideos() {
    document.querySelectorAll(".youtube-player[data-id]").forEach(function (player) {
        var button = player.querySelector(".youtube-player-button") || createYouTubeButton(player);
        button.addEventListener("click", function () { playYouTubeVideo(player); });
    });
}

window.addEventListener('DOMContentLoaded', () => {
    let scrollPos = 0;
    const mainNav = document.getElementById('mainNav');
    const headerHeight = mainNav.clientHeight;
    window.addEventListener('scroll', function() {
        const currentTop = document.body.getBoundingClientRect().top * -1;
        if ( currentTop < scrollPos) {
            // Scrolling Up
            if (currentTop > 0 && mainNav.classList.contains('is-fixed')) {
                mainNav.classList.add('is-visible');
            } else {
                mainNav.classList.remove('is-visible', 'is-fixed');
            }
        } else {
            // Scrolling Down
            mainNav.classList.remove(['is-visible']);
            if (currentTop > headerHeight && !mainNav.classList.contains('is-fixed')) {
                mainNav.classList.add('is-fixed');
            }
        }
        scrollPos = currentTop;
    });

    initYouTubeVideos();
})
