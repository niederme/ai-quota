const themeStorageKey = "aiquota-theme";
const legacyThemeStorageKey = "aiquota-docs-theme";
const themeColorByMode = {
  dark: "#0b060f",
  light: "#f4f1f7",
};

const root = document.documentElement;
const themeMediaQuery = window.matchMedia("(prefers-color-scheme: light)");
const themeColorMeta = document.querySelector('meta[name="theme-color"]');
const themeButtons = Array.from(document.querySelectorAll("[data-theme-choice]"));

const readStorage = (key) => {
  try {
    return window.localStorage.getItem(key);
  } catch (error) {
    return null;
  }
};

const writeStorage = (key, value) => {
  try {
    if (value === null) {
      window.localStorage.removeItem(key);
    } else {
      window.localStorage.setItem(key, value);
    }
  } catch (error) {}
};

// Carry a choice made on the 1.x site over to the new key.
const legacyTheme = readStorage(legacyThemeStorageKey);
if (legacyTheme !== null) {
  if (readStorage(themeStorageKey) === null && (legacyTheme === "light" || legacyTheme === "dark")) {
    writeStorage(themeStorageKey, legacyTheme);
  }
  writeStorage(legacyThemeStorageKey, null);
}

const getThemeMode = () => {
  const storedTheme = readStorage(themeStorageKey);
  return storedTheme === "light" || storedTheme === "dark" ? storedTheme : "system";
};

const applyThemeMode = (mode) => {
  const theme = mode === "system" ? (themeMediaQuery.matches ? "light" : "dark") : mode;
  root.dataset.theme = theme;

  if (themeColorMeta) {
    themeColorMeta.setAttribute("content", themeColorByMode[theme]);
  }

  themeButtons.forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.themeChoice === mode));
  });
};

applyThemeMode(getThemeMode());

themeButtons.forEach((button) => {
  button.addEventListener("click", () => {
    const mode = button.dataset.themeChoice;
    writeStorage(themeStorageKey, mode === "system" ? null : mode);
    applyThemeMode(mode);
  });
});

themeMediaQuery.addEventListener("change", () => {
  if (getThemeMode() === "system") {
    applyThemeMode("system");
  }
});

// Nav: raised shadow once the page scrolls, and the narrow-screen menu.
const nav = document.querySelector("[data-nav]");

if (nav) {
  const syncRaised = () => {
    nav.classList.toggle("aq-nav--raised", window.scrollY > 8);
  };
  syncRaised();
  window.addEventListener("scroll", syncRaised, { passive: true });
}

const menuToggle = document.querySelector("[data-menu-toggle]");
const menu = menuToggle ? document.getElementById(menuToggle.getAttribute("aria-controls")) : null;

let closeMenu = () => {};

if (menuToggle && menu) {
  const setMenuOpen = (open) => {
    menuToggle.setAttribute("aria-expanded", String(open));
    menu.hidden = !open;
  };

  closeMenu = () => setMenuOpen(false);

  menuToggle.addEventListener("click", () => {
    setMenuOpen(menuToggle.getAttribute("aria-expanded") !== "true");
  });

  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !menu.hidden) {
      setMenuOpen(false);
      menuToggle.focus();
    }
  });

  window.matchMedia("(min-width: 760px)").addEventListener("change", (event) => {
    if (event.matches) {
      setMenuOpen(false);
    }
  });
}

// Quota dials sweep in the first time they scroll into view.
const dials = Array.from(document.querySelectorAll(".aq-dial, .aq-adial"));
const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

if (reducedMotion || !("IntersectionObserver" in window)) {
  dials.forEach((dial) => dial.classList.add("is-shown"));
} else {
  const dialObserver = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add("is-shown");
          dialObserver.unobserve(entry.target);
        }
      });
    },
    { threshold: 0.4 }
  );
  dials.forEach((dial) => dialObserver.observe(dial));
}

// Sample reset notices: dismissing hides them; some offer "Show again".
document.querySelectorAll("[data-notice]").forEach((notice) => {
  const dismissed = notice.parentElement.querySelector("[data-notice-dismissed]");
  const dismiss = notice.querySelector("[data-notice-dismiss]");
  const restore = dismissed ? dismissed.querySelector("[data-notice-restore]") : null;

  dismiss.addEventListener("click", () => {
    notice.hidden = true;
    if (dismissed) {
      dismissed.hidden = false;
      if (restore) {
        restore.focus();
      }
    }
  });

  if (restore) {
    restore.addEventListener("click", () => {
      dismissed.hidden = true;
      notice.hidden = false;
      dismiss.focus();
    });
  }
});

// FAQ: one answer open at a time.
document.querySelectorAll("[data-faq]").forEach((list) => {
  const items = Array.from(list.querySelectorAll("details"));
  items.forEach((item) => {
    item.addEventListener("toggle", () => {
      if (!item.open) {
        return;
      }
      items.forEach((other) => {
        if (other !== item && other.open) {
          other.open = false;
        }
      });
    });
  });
});

// Get AIQuota: the nav Download button opens a dialog with the store badges.
// Without <dialog> support the button falls back to the download band.
const getDialog = document.getElementById("get-aiquota");

if (getDialog && typeof getDialog.showModal === "function") {
  const closeButton = getDialog.querySelector("[data-get-close]");

  document.querySelectorAll("[data-get-open]").forEach((opener) => {
    opener.addEventListener("click", (event) => {
      event.preventDefault();
      closeMenu();
      getDialog.showModal();
      closeButton.focus();
    });
  });

  closeButton.addEventListener("click", () => getDialog.close());

  // A click on the blurred backdrop lands on the dialog element itself.
  getDialog.addEventListener("click", (event) => {
    if (event.target === getDialog) {
      getDialog.close();
    }
  });
}

// Mock captions shrink to fit their line, the way the apps' widgets scale text
// down, so longer translations of "5h reset in 2h 14m" stay on one line.
const fitCaptions = () => {
  document.querySelectorAll(".widget__reset, .widget__foot, .aq-acct--sm .aq-acct__cap").forEach((caption) => {
    caption.style.fontSize = "";
    let size = parseFloat(getComputedStyle(caption).fontSize);
    while (caption.scrollWidth > caption.clientWidth + 0.5 && size > 7) {
      size -= 0.25;
      caption.style.fontSize = `${size}px`;
    }
  });
};

fitCaptions();
if (document.fonts && document.fonts.ready) {
  document.fonts.ready.then(fitCaptions);
}
window.addEventListener("resize", fitCaptions, { passive: true });

// Language picker: remember a pick so English pages stop sending this visitor
// to their browser's language, and close the list on Escape or an outside click.
const languageStorageKey = "aiquota-language";

document.querySelectorAll("[data-lang-picker]").forEach((picker) => {
  picker.querySelectorAll("a[data-lang]").forEach((link) => {
    link.addEventListener("click", () => writeStorage(languageStorageKey, link.dataset.lang));
  });

  document.addEventListener("click", (event) => {
    if (picker.open && !picker.contains(event.target)) {
      picker.open = false;
    }
  });

  picker.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && picker.open) {
      picker.open = false;
      picker.querySelector("summary").focus();
    }
  });
});

// Website analytics (Google Analytics). Visitors in Europe are asked first and
// nothing loads until they allow it; elsewhere it loads unless they declined.
// The Privacy Policy has a button that reopens the question for anyone.
const analyticsMeasurementId = "G-Q3V8MMZK75";
const analyticsHost = "aiquota.app";
const analyticsStorageKey = "aiquota-analytics";
const consentNotice = document.querySelector("[data-consent]");

// The EEA, the UK and Switzerland, judged by the browser's time zone. Zones
// outside "Europe/" belong to those countries too. An unknown zone is asked.
const consentZones = [
  "Africa/Ceuta", "America/Cayenne", "America/Guadeloupe", "America/Marigot", "America/Martinique",
  "Arctic/Longyearbyen", "Asia/Famagusta", "Asia/Nicosia", "Atlantic/Azores", "Atlantic/Canary",
  "Atlantic/Faroe", "Atlantic/Madeira", "Atlantic/Reykjavik", "Indian/Mayotte", "Indian/Reunion",
];

const needsConsent = () => {
  let zone = "";
  try {
    zone = Intl.DateTimeFormat().resolvedOptions().timeZone || "";
  } catch (error) {}
  return zone === "" || zone === "UTC" || zone.startsWith("Etc/") || zone.startsWith("Europe/") || consentZones.includes(zone);
};

let analyticsLoaded = false;

const loadAnalytics = () => {
  window[`ga-disable-${analyticsMeasurementId}`] = false;
  if (analyticsLoaded || window.location.hostname !== analyticsHost) {
    return;
  }
  analyticsLoaded = true;

  window.dataLayer = window.dataLayer || [];
  window.gtag = function () {
    window.dataLayer.push(arguments);
  };
  window.gtag("js", new Date());

  // An English page that sent this visitor to their language saved where they
  // came from, since the redirect leaves this site as the referrer.
  const settings = {};
  try {
    const referrer = window.sessionStorage.getItem("aiquota-referrer");
    window.sessionStorage.removeItem("aiquota-referrer");
    if (referrer) {
      settings.page_referrer = referrer;
    }
  } catch (error) {}
  window.gtag("config", analyticsMeasurementId, settings);

  const script = document.createElement("script");
  script.async = true;
  script.src = `https://www.googletagmanager.com/gtag/js?id=${analyticsMeasurementId}`;
  document.head.append(script);
};

const stopAnalytics = () => {
  window[`ga-disable-${analyticsMeasurementId}`] = true;
  document.cookie.split(";").forEach((cookie) => {
    const name = cookie.split("=")[0].trim();
    if (name === "_ga" || name.startsWith("_ga_")) {
      document.cookie = `${name}=; Max-Age=0; path=/; domain=.${analyticsHost}`;
      document.cookie = `${name}=; Max-Age=0; path=/`;
    }
  });
};

if (analyticsMeasurementId) {
  const choice = readStorage(analyticsStorageKey);

  if (choice === "granted") {
    loadAnalytics();
  } else if (choice !== "denied" && navigator.globalPrivacyControl !== true) {
    if (!needsConsent()) {
      loadAnalytics();
    } else if (consentNotice) {
      consentNotice.hidden = false;
    }
  }

  if (consentNotice) {
    consentNotice.querySelectorAll("[data-consent-choice]").forEach((button) => {
      button.addEventListener("click", () => {
        const granted = button.dataset.consentChoice === "granted";
        writeStorage(analyticsStorageKey, granted ? "granted" : "denied");
        if (granted) {
          loadAnalytics();
        } else {
          stopAnalytics();
        }
        consentNotice.hidden = true;
      });
    });

    document.querySelectorAll("[data-consent-open]").forEach((opener) => {
      opener.addEventListener("click", () => {
        consentNotice.hidden = false;
        consentNotice.querySelector("[data-consent-choice]").focus();
      });
    });
  }
} else {
  document.querySelectorAll("[data-consent-open]").forEach((opener) => {
    opener.closest("p").hidden = true;
  });
}

// App Store campaign link: every App Store button carries Apple's campaign
// tokens, so App Store Connect can show downloads that started on this site
// (Analytics > Acquisition > Campaigns). The provider token comes from a
// campaign link generated in App Store Connect and is the same for every
// campaign. One campaign for the whole site, because Apple only shows a
// campaign once it has five first-time downloads.
const appStoreProviderToken = "";
const appStoreCampaign = "website";

if (appStoreProviderToken) {
  document.querySelectorAll('a[href^="https://apps.apple.com/"]').forEach((link) => {
    const url = new URL(link.href);
    url.searchParams.set("pt", appStoreProviderToken);
    url.searchParams.set("ct", appStoreCampaign);
    url.searchParams.set("mt", "8");
    link.href = url.href;
  });
}
