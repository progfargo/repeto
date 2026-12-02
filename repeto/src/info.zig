//! Info sekmesinin metinleri. Kaynak: eski web sürümünün veritabanı
//! (textContent 'about' ve faq tabloları, 2026-11-04 itibarıyla).
//! Web sürümüne özgü FAQ maddeleri (üyelik, PWA kurulumu, tarayıcıdan
//! paylaşma, telefonda tarayıcıyla kullanma) çıkarıldı; hint maddesindeki
//! menü yolu bu uygulamaya göre uyarlandı.

pub const about_title = "About repeto";

pub const about = [_][*:0]const u8{
    "Hey there!",
    "Ever read something brilliant, nodded along, and then completely forgot it two days later? Yeah, us too. That's why we built repeto.",
    "repeto is a simple tool based on spaced repetition \u{2014} a learning technique backed by decades of research in memory and learning science. The idea is straightforward: you don't need to review something every single day. You just need to review it at the right time, right before your brain is about to forget it.",
    "Here's how it works: when you learn something new, repeto reminds you to revisit it after 1 day, then 3 days, then 1 week, 2 weeks, and finally 1 month. Each review strengthens the memory, making it stick a little longer each time. By the fifth review, the information is considered consolidated in long-term memory.",
    "The science behind this is called the \"forgetting curve,\" discovered by Hermann Ebbinghaus in 1885. He showed that memories fade exponentially \u{2014} but a well-timed review resets the curve and makes the memory more durable. Each review signals to the brain that the information is important, and the forgetting curve gradually flattens. After 5 reviews, you can retain the material for months or even years.",
    "The key insight? Infrequent but well-timed review is far more effective than frequent but random review. The approach of \"I'll review in the evening what I read this morning\" doesn't work \u{2014} the intervals need to be genuinely long.",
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
        .a = "Spaced repetition is a learning method where you review material at increasing intervals \u{2014} for example, after 1 day, 3 days, 1 week, 2 weeks, and 1 month. Each review makes the memory stronger and longer-lasting.",
    },
    .{
        .q = "Why does spaced repetition work?",
        .a = "Our brains naturally forget things over time \u{2014} this is called the forgetting curve, discovered by Hermann Ebbinghaus in 1885. Each well-timed review resets this curve and tells your brain the information is important. After about 5 reviews, the material sticks for months or even years.",
    },
    .{
        .q = "Is repeto free?",
        .a = "Yes, repeto is completely free to use.",
    },
    .{
        .q = "How often will repeto remind me to review?",
        .a = "repeto follows a schedule based on research: 1 day after learning, then 3 days, 1 week, 2 weeks, and finally 1 month. By the fifth review, the information is typically locked into your long-term memory.",
    },
    .{
        .q = "What kind of things can I learn with repeto?",
        .a = "Anything you want to remember \u{2014} vocabulary, concepts, facts, formulas, programming syntax, historical dates, or any knowledge you want to retain long-term.",
    },
    .{
        .q = "What is the forgetting curve?",
        .a = "The forgetting curve shows how quickly we forget new information. Without review, we can lose up to 70% of what we learned within 24 hours. Spaced repetition fights this by timing your reviews just before you are about to forget.",
    },
    .{
        .q = "How is repeto different from Anki or Quizlet?",
        .a = "repeto is intentionally minimal. There are no complex settings, no deck management, no plugins. You add what you learned, and repeto handles the rest. It is designed to get out of your way so you can focus on learning.",
    },
    .{
        .q = "How much time do I need per day?",
        .a = "Most users spend about 10-20 minutes a day on reviews. The key is consistency \u{2014} a short daily session is far more effective than long, irregular study sessions.",
    },
    .{
        .q = "How do hints work?",
        .a = "Hints turn parts of your memos into smart clickable links. Write a line in the form \"prefix: text\" \u{2014} for example, \"define: cogitate\" becomes a link that opens a Google definition search. Two hints are pre-installed: \"define:\" for word definitions and \"link:\" for plain URLs. Manage your own hints on the Hints tab. While reviewing, use the eye icon at the top of the Today and Memo screens to hide or show the hint prefix.",
    },
};
