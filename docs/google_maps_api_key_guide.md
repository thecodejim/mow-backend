# Google Maps API Key Setup and Security Guide

This guide will walk you through creating, configuring, and securing a Google Maps API key for the Routes Planner feature.

---

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Creating a Google Cloud Project](#creating-a-google-cloud-project)
3. [Enabling Required APIs](#enabling-required-apis)
4. [Creating an API Key](#creating-an-api-key)
5. [Securing Your API Key](#securing-your-api-key)
6. [Setting Up Billing](#setting-up-billing)
7. [Adding the Key to Your Application](#adding-the-key-to-your-application)
8. [Monitoring Usage](#monitoring-usage)
9. [Troubleshooting](#troubleshooting)
10. [Key Rotation](#key-rotation)

---

## Prerequisites

- A Google account
- Access to [Google Cloud Console](https://console.cloud.google.com/)
- Access to the MoW-Backend repository
- MoW-Backend code checked out and running locally

---

## Creating a Google Cloud Project

1. **Go to Google Cloud Console**
   - Navigate to: https://console.cloud.google.com/

2. **Create a New Project** (or select an existing one)
   - Click the project dropdown at the top of the page
   - Click **"New Project"**
   - Enter a project name: `your-app-name-routes` (or similar)
   - Click **"Create"**
   - Wait for the project to be created (takes a few seconds)

3. **Select Your Project**
   - Make sure your new project is selected in the project dropdown

---

## Enabling Required APIs

You need to enable four Google Maps APIs for the Routes Planner to work:

### 1. Maps JavaScript API

- In the left sidebar, go to **"APIs & Services"** → **"Library"**
- Search for: `Maps JavaScript API`
- Click on **"Maps JavaScript API"**
- Click **"Enable"**
- Wait for it to enable (takes a few seconds)

### 2. Geocoding API

- Click **"Library"** again (or go back)
- Search for: `Geocoding API`
- Click on **"Geocoding API"**
- Click **"Enable"**

### 3. Directions API

- Go back to Library
- Search for: `Directions API`
- Click on **"Directions API"**
- Click **"Enable"**

### 4. Places API (Optional but Recommended)

- Go back to Library
- Search for: `Places API`
- Click on **"Places API"**
- Click **"Enable"**

**Summary of Required APIs:**
- ✅ Maps JavaScript API
- ✅ Geocoding API
- ✅ Directions API
- ✅ Places API (optional)

---

## Creating an API Key

1. **Navigate to Credentials**
   - In the left sidebar, click **"APIs & Services"** → **"Credentials"**

2. **Create New Credentials**
   - Click **"+ CREATE CREDENTIALS"** at the top
   - Select **"API key"**
   - An API key will be created automatically
   - A dialog will appear showing your new API key

3. **Copy Your API Key**
   - Copy the API key that was generated
   - Store it temporarily in a secure location (you'll add it to `.env` later)
   - **Do NOT close this dialog yet** - click **"RESTRICT KEY"** to continue

---

## Securing Your API Key

**⚠️ CRITICAL: Never commit API keys to version control!**

### Step 1: Rename Your API Key (Optional but Recommended)

- Give your key a descriptive name: `Routes Planner - [Environment]`
  - Example: `Routes Planner - Development`
  - Example: `Routes Planner - Production`

### Step 2: Set Application Restrictions

This is the **most important security step**.

1. **Select "HTTP referrers (web sites)"**

2. **Add Website Restrictions:**

   For **Development**:
   ```
   http://localhost:8000/*
   http://127.0.0.1:8000/*
   ```

   For **Production**, add your actual domains:
   ```
   https://yourdomain.com/*
   https://www.yourdomain.com/*
   https://admin.yourdomain.com/*
   ...
   etc
   ```

3. **Important Notes:**
   - The `/*` at the end means "all paths on this domain"
   - You can add multiple referrers (one per line)
   - For production, **never** include `http://` (only `https://`)
   - For production, **remove** localhost URLs

### Step 3: Set API Restrictions

1. **Select "Restrict key"** (not "Don't restrict key")

2. **Check ONLY these APIs:**
   - ✅ Maps JavaScript API
   - ✅ Geocoding API
   - ✅ Directions API
   - ✅ Places API (if you enabled it)
   - ❌ **Uncheck everything else**

3. **Why restrict APIs?**
   - If someone steals your key, they can only use these specific APIs
   - Prevents unauthorized use of expensive APIs (like Cloud Vision, etc.)

### Step 4: Save Your Restrictions

- Click **"SAVE"** at the bottom
- Your API key is now secured!

---

## Setting Up Billing

**Google Maps requires billing to be enabled**, even though they provide free credits.

### Free Tier (as of 2024)

Google provides **$200 in free credits per month**, which covers:
- ~28,000 map loads per month
- ~40,000 geocoding requests per month
- ~40,000 directions requests per month

This is usually **more than enough** for development and small production apps.

### Enable Billing

1. **Go to Billing**
   - In the left sidebar, click **"Billing"**
   - Or go to: https://console.cloud.google.com/billing

2. **Link a Billing Account**
   - Click **"Link a billing account"**
   - If you don't have one, click **"Create billing account"**
   - Enter your payment information
   - You **will not be charged** unless you exceed the free tier

3. **Set Budget Alerts (Recommended)**
   - Go to **"Budgets & alerts"**
   - Click **"CREATE BUDGET"**
   - Set a budget (e.g., $50/month)
   - Set alerts at 50%, 90%, and 100%
   - Add your email to receive notifications

---

## Adding the Key to Your Application

### Development Environment

1. **Locate your `.env` file**
   ```
   <project_root>/.env
   ```


2. **Add the API key**
   ```bash
   # Google Maps API
   GOOGLE_MAPS_API_KEY=your_actual_api_key_here
   ```
   (this should already be set up but double check)


4. **Add to Docker:**
   
   **Docker Compose - Base**
   ```yaml
   environment:
     GOOGLE_MAPS_API_KEY: ${GOOGLE_MAPS_API_KEY}
   ```
   (this should already be set up but double check)


4. **Run the app:**

   ```yaml
   make up
   ```

5. **Verify the key is loaded**
   ```bash
   cd <project_root>
   make dj-shell
   python manage.py shell
   ```

   Then in the django shell:
   ```python
   from mow.env import GOOGLE_MAPS_API_KEY
   print(f"API Key loaded: {GOOGLE_MAPS_API_KEY[:10]}...")
   print(f"Key length: {len(GOOGLE_MAPS_API_KEY)}")
   ```

   You should see the first 10 characters of your key and a length of ~39 characters.


### Production Environment

1. **Use environment variables** (never hardcode in settings)



2. **Use separate keys for each environment**
   - Create one key for development
   - Create another key for production
   - Each with appropriate domain restrictions

---

## Monitoring Usage

### Check API Usage

1. **Go to Google Cloud Console**
   - Navigate to **"APIs & Services"** → **"Dashboard"**

2. **View Metrics**
   - You'll see graphs showing:
     - Requests per day
     - Errors
     - Latency
   - Click on each API to see detailed metrics

3. **Set Up Monitoring Alerts**
   - Go to **"APIs & Services"** → **"Quotas"**
   - Click on any quota
   - Click **"MANAGE IN CLOUD CONSOLE"**
   - Set up alerts for usage thresholds

### Check Billing

1. **Go to Billing**
   - Left sidebar → **"Billing"**
   - View **"Reports"** to see actual costs

2. **Review Monthly**
   - Check at the end of each month
   - Google sends email reports automatically
   - Watch for unexpected spikes

---

## Troubleshooting

### "This page can't load Google Maps correctly"

**Possible causes:**

1. **Billing not enabled**
   - Solution: Enable billing (see [Setting Up Billing](#setting-up-billing))

2. **API not enabled**
   - Solution: Check all 4 APIs are enabled (see [Enabling Required APIs](#enabling-required-apis))

3. **Domain not in referrer list**
   - Solution: Add your domain to HTTP referrers (see [Securing Your API Key](#securing-your-api-key))

4. **API key invalid**
   - Solution: Verify the key in `.env` matches Google Cloud Console

5. **API key not found**
   - Solution: Verify the key is in `.env` and also being passed to Docker Compose for the django app

### "RefererNotAllowedMapError"

**Cause:** Your current domain is not in the HTTP referrers list

**Solution:**
1. Go to **"APIs & Services"** → **"Credentials"**
2. Click on your API key
3. Add the missing domain to **"HTTP referrers"**
4. Include the `/*` wildcard
5. Click **"SAVE"**
6. Wait 5 minutes for changes to propagate

### "ApiNotActivatedMapError"

**Cause:** One of the required APIs is not enabled

**Solution:**
1. Go to **"APIs & Services"** → **"Library"**
2. Search for the API mentioned in the error
3. Click **"Enable"**
4. Wait a few minutes

### Maps not loading on localhost

**Cause:** Localhost referrers not added

**Solution:**
Add both of these to HTTP referrers:
```
http://localhost:8000/*
http://127.0.0.1:8000/*
```

### Browser console shows API key

**This is normal!** Google Maps JavaScript API keys are meant to be visible in the browser. Security comes from:
- HTTP referrer restrictions (domain whitelist)
- API restrictions (only Maps APIs)
- Usage quotas

---

## Key Rotation

### When to Rotate

Rotate your API key if:
- It was accidentally committed to a public repository
- A team member with access leaves
- You suspect it has been compromised
- As part of regular security hygiene (every 6-12 months)

### How to Rotate

1. **Create a New API Key**
   - Follow steps in [Creating an API Key](#creating-an-api-key)
   - Apply the same restrictions as your old key

2. **Update Application**
   - Update `.env` files with the new key
   - Update production environment variables
   - Deploy the changes

3. **Test the New Key**
   - Verify maps load correctly
   - Test geocoding and directions
   - Check for any errors

4. **Delete the Old Key**
   - Go to **"APIs & Services"** → **"Credentials"**
   - Click the **trash icon** next to the old key
   - Confirm deletion

5. **Monitor for Issues**
   - Check error logs for any systems still using the old key
   - Watch for increased error rates

---

## Best Practices Summary

✅ **DO:**
- Use separate keys for development and production
- Set HTTP referrer restrictions for all keys
- Restrict keys to only necessary APIs
- Enable billing and set budget alerts
- Monitor usage regularly
- Rotate keys periodically
- Use environment variables (never hardcode)

❌ **DON'T:**
- Commit API keys to version control
- Share keys via email or chat
- Use the same key across multiple projects
- Leave keys unrestricted
- Ignore unusual usage spikes
- Use server-side API keys in browser code

---

## Quick Reference

### Key Locations

- **Google Cloud Console:** https://console.cloud.google.com/
- **API Credentials:** Console → APIs & Services → Credentials
- **Billing:** Console → Billing
- **Usage Monitoring:** Console → APIs & Services → Dashboard

### Required APIs

1. Maps JavaScript API
2. Geocoding API
3. Directions API
4. Places API (optional)

### Environment Variable

```bash
GOOGLE_MAPS_API_KEY=your_api_key_here
```

### Production Checklist

- [ ] Separate API key created for production
- [ ] HTTP referrers set to production domains only (HTTPS)
- [ ] API restrictions applied
- [ ] Billing enabled with budget alerts
- [ ] Key stored as environment variable
- [ ] `.env` file in `.gitignore`
- [ ] Usage monitoring set up
- [ ] Team trained on key security

---

## Support

If you encounter issues:

1. **Check Google Maps Platform documentation:** https://developers.google.com/maps/documentation
2. **Review Google Cloud Console errors:** APIs & Services → Dashboard
3. **Check browser console** for specific error messages
4. **Review this guide's [Troubleshooting](#troubleshooting) section**

---

**Last Updated:** 2025-10-08  
**Maintained By:** James Smith