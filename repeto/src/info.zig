//! Texts for the Info tab. Source: the old web version's database
//! (textContent 'about' and faq tables, as of 2026-11-04).
//! Web-only FAQ entries (accounts, PWA install, sharing from the browser,
//! using it in a phone browser) were removed; the menu path in the hint
//! entry was adapted to this app.

pub const about_title = "About repeto";

pub const about = [_][*:0]const u8{
    "Hey there!",
    "Ever read something brilliant, nodded along, and then completely forgot it two days later? Yeah, us too. That's why we built repeto.",
    "repeto is a simple tool based on spaced repetition \u{2014} a learning technique backed by decades of research in memory and learning science. The idea is straightforward: you don't need to review something every single day. You just need to review it at the right time, right before your brain is about to forget it.",
    "Here's how it works: the day you add something counts as your first encounter. repeto then brings it back after 3 days, 9 days, 1 month, and finally 2 months. Each review strengthens the memory, making it stick a little longer each time. By the fifth encounter, the information is well on its way into long-term memory.",
    "The science behind this is called the \"forgetting curve,\" discovered by Hermann Ebbinghaus in 1885. He showed that memories fade exponentially \u{2014} but a well-timed review resets the curve and makes the memory more durable. Each review signals to the brain that the information is important, and the forgetting curve gradually flattens. After a few well-timed reviews, you can retain the material for months or even years.",
    "The key insight? Infrequent but well-timed review is far more effective than frequent but random review. The approach of \"I'll review in the evening what I read this morning\" doesn't work \u{2014} the intervals need to be genuinely long.",
    "The idea comes from Derek Sivers' article \"Memorizing a programming language using spaced repetition software\" (sive.rs/srs).",
    "We didn't try to build the fanciest app out there. repeto is minimal, fast, and gets out of your way. Add what you've learned, and let repeto handle the timing. That's it.",
    "Happy learning!",
};

pub const Faq = struct { q: [*:0]const u8, a: [*:0]const u8 };

pub const faq = [_]Faq{
    .{
        .q = "What is repeto?",
        .a = "repeto is a simple tool that helps you remember what you learn using a proven technique called spaced repetition. You add the things you want to remember, and repeto reminds you to review them at the right time.",
    },
    .{
        .q = "What is spaced repetition?",
        .a = "Spaced repetition is a learning method where you review material at increasing intervals \u{2014} for example, after 3 days, 9 days, 1 month, and 2 months. Each review makes the memory stronger and longer-lasting.",
    },
    .{
        .q = "Why does spaced repetition work?",
        .a = "Our brains naturally forget things over time \u{2014} this is called the forgetting curve, discovered by Hermann Ebbinghaus in 1885. Each well-timed review resets this curve and tells your brain the information is important. After a few well-timed reviews, the material sticks for months or even years.",
    },
    .{
        .q = "Is repeto free?",
        .a = "Yes. repeto is free and open source (MIT License), with no ads and no account.",
    },
    .{
        .q = "How often will repeto remind me to review?",
        .a = "The day you add a memo is your first encounter. After that it comes back 3 days, 9 days, 1 month and 2 months later: five encounters in all, at growing intervals.",
    },
    .{
        .q = "What kind of things can I learn with repeto?",
        .a = "Anything you want to remember \u{2014} vocabulary, concepts, facts, formulas, programming syntax, historical dates, or any knowledge you want to retain long-term.",
    },
    .{
        .q = "What is the forgetting curve?",
        .a = "The forgetting curve shows how quickly we forget new information when we don't review it: fast at first, then more slowly. Spaced repetition fights this by timing your reviews just before you are about to forget.",
    },
    .{
        .q = "How is repeto different from Anki or Quizlet?",
        .a = "repeto is intentionally minimal. There are no complex settings, no deck management, no plugins. You add what you learned, and repeto handles the rest. It is designed to get out of your way so you can focus on learning.",
    },
    .{
        .q = "How much time do I need per day?",
        .a = "Only a few minutes, depending on how much you add. Derek Sivers, whose article inspired repeto, spends about 20 minutes a day. The key is consistency \u{2014} a short daily session is far more effective than long, irregular study sessions.",
    },
    .{
        .q = "What does the Today page show?",
        .a = "The memos due for review today: the ones you added 3, 9, 30 or 60 days ago. The five dots on each card stand for the day you added it and the four review days; the filled ones have passed. Tap a card once you have reviewed it, and repeto won't remind you of it again today.",
    },
    .{
        .q = "How do reminders work?",
        .a = "Between 09:00 and 22:00, repeto checks every 10 minutes for a memo due today that you haven't reviewed yet, and sends a notification for it. So your reviews come one at a time, spread over the day. Tapping the notification opens the memo's link, or repeto if the memo has no link.",
    },
    .{
        .q = "Why don't my reminders arrive?",
        .a = "Some phones stop apps to save battery, and a stopped app can't send reminders until you open it again. Allow auto-start or background activity for repeto in your phone's settings (on TCL phones: Smart Manager > Auto-start), lock repeto in the recent apps screen if your phone offers it, and don't swipe it away there. Also check that notifications are allowed for repeto.",
    },
    .{
        .q = "What happens to old memos?",
        .a = "A memo is deleted automatically 61 days after you added it, once its last review is behind it. If you want to keep something for good, write it down somewhere else too.",
    },
    .{
        .q = "Where are my memos stored?",
        .a = "Only on your phone. repeto needs no internet connection and no account, and sends nothing anywhere. There is no backup either: if you uninstall repeto, your memos are gone.",
    },
    .{
        .q = "How long can a memo be?",
        .a = "Up to 250 characters. Keep each memo to one small fact: short memos are easier to review.",
    },
    .{
        .q = "How do hints work?",
        .a = "Hints turn parts of your memos into smart clickable links. Write a line in the form \"prefix: text\" \u{2014} for example, \"define: cogitate\" becomes a link that opens a Google definition search. Two hints are pre-installed: \"define:\" for word definitions and \"link:\" for plain URLs. Manage your own hints on the Hints tab. While reviewing, use the eye icon at the top of the Today and Memo screens to hide or show the hint prefix.",
    },
};
